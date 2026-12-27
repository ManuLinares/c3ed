module c3ed;
import std, libc, lsp, uri, analyzer;

const sz MAX_LSP_DOCUMENT_SIZE = 8 * 1024 * 1024;
const double MIN_LSP_RESTART_SECONDS = 10;

enum LspRequest : (String method)
{
	INITIALIZE { "initialize" },
	COMPLETION { "textDocument/completion" },
	RESOLVE { "completionItem/resolve" },
	DEFINITION { "textDocument/definition" },
	REFERENCES { "textDocument/references" },
	RENAME { "textDocument/rename" },
	HOVER { "textDocument/hover" },
	SIGNATURE { "textDocument/signatureHelp" },
	OUTLINE { "textDocument/documentSymbol" },
	NEXT_SYMBOL { "textDocument/documentSymbol" },
	FORMAT { "textDocument/formatting" },
	FORMAT_RANGE { "textDocument/rangeFormatting" },
}

struct LspCall <Params> @private
{
	String jsonrpc;
	int id;
	String method;
	Params params;
}

struct LspNotification <Params> @private
{
	String jsonrpc;
	String method;
	Params params;
}

struct LspReply <Result> @private
{
	Result result;
}

struct LspEnvelope @private
{
	int id;
	String method;
}

<* An edit the language server does not know yet. *>
struct PendingEdit
{
	LspRange range;
	String text;
}

<*
 Runs c3ls as a second process of this executable and talks to it over its stdin and stdout. A thread for each
 direction keeps the editor from waiting for it.
*>
struct LspClient
{
	Process process;
	Thread reader;
	Thread writer;
	<* Messages from the server. An empty one means that it ended. *>
	UnboundedChannel{String}* inbox;
	UnboundedChannel{String}* outbox;
	String root_dir;
	double start_time;
	bool is_running;
	bool is_ready;
	int last_id;
	<* The id of the last request of each kind, or 0. Answers to older ones are dropped. *>
	int[LspRequest::len] pending;
}

fn String? get_executable_path() @private
{
	$switch:
		$case env::LINUX:
			return "/proc/self/exe";
		$case env::WIN32:
			Char16[1024] path;
			uint len = win32::getModuleFileNameW(null, &path, path.len);
			if (len == 0 || len == path.len) return NOT_FOUND~;
			return string::from_utf16(tmem, path[:len]);
		$default:
			return env::executable_path();
	$endswitch
}

<* @param [in] root_dir : "The folder to analyze. It must outlive the client" *>
fn void? start_client(LspClient* client, String root_dir)
{
	Process process = process::spawn({ get_executable_path()!, "--lsp" }, INHERIT_ENV | NO_WINDOW, in: process::CAPTURE, out: process::CAPTURE, err: process::INHERIT)!;
	$if !env::WIN32:
		// Keeps a write to a dead server from ending the editor.
		libc::signal(libc::SIGPIPE, fn void(CInt) {});
	$endif
	*client = {
		.process = process,
		.inbox = channel::create_unbounded{String}(mem)!!,
		.outbox = channel::create_unbounded{String}(mem)!!,
		.root_dir = root_dir,
		.start_time = platform::get_time(),
		.is_running = true
	};
	client.reader.create(&read_from_server, client)!!;
	client.writer.create(&write_to_server, client)!!;
	send_request(client, INITIALIZE, (InitializeParams){
		.client_info = { .name = "c3ed" },
		.trace = OFF,
		.root_uri = get_file_uri(root_dir),
		.capabilities.text_document = {
			.document_symbol.hierarchical_support = true,
			.completion.completion_item.snippet_support = true
		}
	});
}

fn void stop_client(LspClient* client)
{
	if (!client.is_running) return;
	client.outbox.close();
	(void)client.process.terminate();
	client.reader.join();
	client.writer.join();
	while (try message = client.inbox.try_pop()) message.free(mem);
	client.inbox.destroy();
	client.outbox.destroy();
	(void)client.process.join();
	client.process.destroy();
	*client = {};
}

fn int read_from_server(void* arg) @private => @pool_init(mem, 64 * 1024)
{
	LspClient* client = arg;
	File output = client.process.stdout();
	while (try message = read_message(&output))
	{
		(void)client.inbox.push(message);
		gfx::wake();
	}
	(void)client.inbox.push({});
	gfx::wake();
	return 0;
}

fn String? read_message(File* input) @private => @pool()
{
	sz length;
	while (true)
	{
		String header = io::treadline(input)!.trim();
		if (!header) break;
		if (header.starts_with("Content-Length:")) length = header["Content-Length:".len..].trim().to_int()!;
	}
	char[] body = alloc::alloc_array(mem, char, length);
	defer catch alloc::free(mem, body.ptr);
	io::read_all(input, body)!;
	return (String)body;
}

fn int write_to_server(void* arg) @private => @pool_init(mem, 64 * 1024)
{
	LspClient* client = arg;
	while (try message = client.outbox.pop())
	{
		(void)client.process.write_stdin(message);
		message.free(mem);
	}
	return 0;
}

macro void send_request(LspClient* client, LspRequest request, params)
{
	client.last_id++;
	client.pending[request.ordinal] = client.last_id;
	LspCall{$Typeof(params)} call = { .jsonrpc = "2.0", .id = client.last_id, .method = request.method, .params = params };
	(void)client.outbox.push(translator::encode(call, tmem).copy(mem));
}

macro void send_notification(LspClient* client, String method, params)
{
	LspNotification{$Typeof(params)} notification = { .jsonrpc = "2.0", .method = method, .params = params };
	(void)client.outbox.push(translator::encode(notification, tmem).copy(mem));
}

fn void LspClient.cancel(&self, LspRequest request)
{
	self.pending[request.ordinal] = 0;
}

<*
 Asks something about a position in `doc`.

 @param [&inout] client
 @param [&inout] doc
 @return "False if the server does not know the document"
*>
fn bool request_at(LspClient* client, LspRequest request, Document* doc, BytePos pos)
{
	if (!sync_document(client, doc)) return false;
	send_request(client, request, (TextDocumentPositionParams){ .document.uri = doc.uri, .position = doc.get_lsp_position(pos) });
	return true;
}

fn bool request_symbols(LspClient* client, LspRequest request, Document* doc)
{
	if (!sync_document(client, doc)) return false;
	send_request(client, request, (DocumentSymbolParams){ .text_document.uri = doc.uri });
	return true;
}

<*
 Asks to format the lines of the selection, or all of `doc` without one.

 @param [&inout] client
 @param [&inout] doc
*>
fn bool request_format(LspClient* client, Document* doc)
{
	if (!sync_document(client, doc)) return false;
	FormattingOptions options = { .tab_size = config::settings.tab_size };
	Cursor* cur = doc.primary_cursor();
	if (cur.has_selection())
	{
		// A selection of whole lines ends at the start of the next one.
		BytePos end = cur.sel_end();
		if (end == doc.get_line_start(end)) end--;
		send_request(client, FORMAT_RANGE, (DocumentRangeFormattingParams){
			.text_document.uri = doc.uri,
			.range = { doc.get_lsp_position(cur.sel_start()), doc.get_lsp_position(end) },
			.options = options
		});
	}
	else
	{
		send_request(client, FORMAT, (DocumentFormattingParams){ .text_document.uri = doc.uri, .options = options });
	}
	doc.format_id = client.last_id;
	doc.format_version = doc.version;
	return true;
}

<*
 Sends the edits made since the last call, or opens the document if it is new.

 @param [&inout] client
 @param [&inout] doc
 @return "False if the server does not know the document"
*>
fn bool sync_document(LspClient* client, Document* doc) => @pool()
{
	if (!client.is_ready) return false;
	if (!doc.uri)
	{
		if (!is_c3_file(doc.filepath) || doc.table.len() > MAX_LSP_DOCUMENT_SIZE) return false;
		doc.uri = get_file_uri(doc.filepath).copy(mem);
		doc.version = 1;
		send_notification(client, "textDocument/didOpen", (DidOpenParams){
			.document = { .uri = doc.uri, .language_id = "c3", .version = doc.version, .text = doc.table.get_text() }
		});
		doc.clear_pending_edits();
		return true;
	}
	if (!doc.pending_edits.len() && !doc.needs_full_sync) return true;

	List{TextDocumentContentChangeEvent} changes;
	changes.tinit();
	if (doc.needs_full_sync)
	{
		changes.push({ .text = doc.table.get_text() });
	}
	else
	{
		foreach (&edit : doc.pending_edits) changes.push({ .range = &edit.range, .text = edit.text });
	}
	doc.version++;
	send_notification(client, "textDocument/didChange", (DidChangeParams){
		.document = { .uri = doc.uri, .version = doc.version },
		.content_changes = changes.array_view()
	});
	doc.clear_pending_edits();
	return true;
}

<*
 The server checks the project again, or loads it again if `doc` is its config.

 @param [&inout] client
*>
fn void send_did_save(LspClient* client, Document* doc) => @pool()
{
	bool is_config = client.is_ready && core::config::is_project_config_file(doc.filepath);
	if (!is_config && !sync_document(client, doc)) return;
	send_notification(client, "textDocument/didSave", (DidSaveParams){ .document.uri = get_file_uri(doc.filepath) });
}

fn void send_did_close(LspClient* client, Document* doc) => @pool()
{
	if (doc.uri && client.is_ready) send_notification(client, "textDocument/didClose", (DidCloseParams){ .document.uri = doc.uri });
	doc.forget_server();
}

fn bool is_c3_file(String path) => path.ends_with(".c3") || path.ends_with(".c3i") || path.ends_with(".c3t");

fn String get_absolute_path(String path) => path.to_absolute_path(tmem) ?? path;

fn String get_file_uri(String path) => uri::from_file_path(tmem, get_absolute_path(path)).to_raw_string(tmem);

<*
 Handles everything the server sent.

 @param [&inout] editor
*>
fn void poll_lsp(Editor* editor, LayoutMetrics* lm)
{
	if (!editor.lsp.is_running) return;
	while (try message = editor.lsp.inbox.try_pop()) @pool()
	{
		defer message.free(mem);
		if (!message)
		{
			restart_lsp(editor);
			return;
		}
		handle_lsp_message(editor, message, lm);
	};
	foreach (&tab : editor.tabs) sync_document(&editor.lsp, &tab.doc);
}

fn void start_lsp(Editor* editor)
{
	if (catch err = start_client(&editor.lsp, editor.workspace.root_dir)) editor.show_status(string::tformat("C3LS FAILED TO START: %s", err));
}

fn void restart_lsp(Editor* editor)
{
	bool ran_long = platform::get_time() - editor.lsp.start_time > MIN_LSP_RESTART_SECONDS;
	stop_client(&editor.lsp);
	foreach (&tab : editor.tabs) tab.doc.forget_server();
	editor.workspace.diagnostics.clear();
	editor.show_status(ran_long ? "C3LS CRASHED, RESTARTING" : "C3LS CRASHED");
	if (ran_long) start_lsp(editor);
}

fn void handle_lsp_message(Editor* editor, String message, LayoutMetrics* lm)
{
	LspEnvelope? envelope = json::unmarshal(tmem, message, LspEnvelope);
	if (catch envelope) return;
	switch (envelope.method)
	{
		case "":
			break;
		case "textDocument/publishDiagnostics":
			if (try found = json::unmarshal(tmem, message, LspNotification{PublishDiagnosticsParams}))
			{
				editor.workspace.diagnostics.set_diagnostics(found.params.uri, found.params.diagnostics);
			}
			return;
		case "window/showMessage":
			if (try shown = json::unmarshal(tmem, message, LspNotification{ShowMessageParams})) editor.show_status(shown.params.message);
			return;
		default:
			return;
	}

	foreach (request : LspRequest::values)
	{
		if (!envelope.id || editor.lsp.pending[request.ordinal] != envelope.id) continue;
		editor.lsp.cancel(request);
		switch (request)
		{
			case INITIALIZE:
				editor.lsp.is_ready = true;
				send_notification(&editor.lsp, "initialized", object::new_obj(tmem));
			case COMPLETION:
				editor.show_completion(get_reply{CompletionResult}(message).items);
			case RESOLVE:
				editor.autocomplete.set_info(envelope.id, get_reply{CompletionItem}(message).documentation.value);
			case DEFINITION:
				LspLocation[] locations = get_reply{LspLocation[]}(message);
				if (locations && editor.modal.kind == NONE) goto_location(editor, locations[0], lm);
			case REFERENCES:
				show_references(editor, get_reply{LspLocation[]}(message));
			case RENAME:
				apply_rename(editor, get_reply{WorkspaceEdit}(message).documentChanges);
			case HOVER:
				editor.show_hover(get_reply{HoverResult}(message).contents.value);
			case SIGNATURE:
				editor.show_signature(get_reply{SignatureHelpResult}(message));
			case OUTLINE:
				editor.modal.set_outline(get_reply{DocumentSymbol[]}(message));
				if (editor.modal.kind == SYMBOL_OUTLINE) editor.modal.update_outline_results(editor.active_doc());
			case NEXT_SYMBOL:
				editor.modal.set_outline(get_reply{DocumentSymbol[]}(message));
				goto_next_symbol(editor, lm);
			case FORMAT:
			case FORMAT_RANGE:
				apply_format(editor, envelope.id, get_reply{TextEdit[]}(message), lm);
		}
		return;
	}
}

<* The result of an answer, or an empty one if the request failed. *>
fn Result get_reply(String message) <Result> @private
{
	return json::unmarshal(tmem, message, LspReply{Result}).result ?? {};
}

fn void goto_location(Editor* editor, LspLocation location, LayoutMetrics* lm)
{
	Uri? target = uri::parse(tmem, location.uri);
	if (catch target) return;
	if (!open_file(editor, target.path)) return;
	Tab* tab = editor.active_tab();
	tab.goto_pos(tab.doc.get_pos_from_lsp(location.range.start), lm);
	editor.history.has_jumped = true;
	editor.reset_cursor_blink();
}
