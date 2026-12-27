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

struct InitializedParams @private
{
	bool unused;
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
fn void? LspClient.start(&self, String root_dir)
{
	Process process = process::spawn({ get_executable_path()!, "--lsp" }, INHERIT_ENV | NO_WINDOW, in: process::CAPTURE, out: process::CAPTURE, err: process::INHERIT)!;
	$if !env::WIN32:
		// Writing to a server that died must fail, not end the editor. Child processes get the default action back.
		libc::signal(libc::SIGPIPE, fn void(CInt) {});
	$endif
	*self = {
		.process = process,
		.inbox = channel::create_unbounded{String}(mem)!!,
		.outbox = channel::create_unbounded{String}(mem)!!,
		.root_dir = root_dir,
		.start_time = platform::get_time(),
		.is_running = true
	};
	self.reader.create(&read_from_server, self)!!;
	self.writer.create(&write_to_server, self)!!;
	self.request(INITIALIZE, (InitializeParams){
		.client_info = { .name = "c3ed" },
		.trace = OFF,
		.root_uri = get_file_uri(root_dir),
		.capabilities.text_document = {
			.document_symbol.hierarchical_support = true,
			.completion.completion_item.snippet_support = true
		}
	});
}

fn void LspClient.stop(&self)
{
	if (!self.is_running) return;
	(void)self.outbox.close();
	(void)self.process.terminate();
	self.reader.join();
	self.writer.join();
	while (try message = self.inbox.try_pop()) message.free(mem);
	self.inbox.destroy();
	self.outbox.destroy();
	(void)self.process.join();
	self.process.destroy();
	*self = {};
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
		// If the server died, the reader notices.
		(void)client.process.write_stdin(message);
		message.free(mem);
	}
	return 0;
}

macro void LspClient.request(&self, LspRequest request, params)
{
	self.last_id++;
	self.pending[request.ordinal] = self.last_id;
	LspCall{$Typeof(params)} call = { .jsonrpc = "2.0", .id = self.last_id, .method = request.method, .params = params };
	(void)self.outbox.push(translator::encode(call, tmem).copy(mem));
}

macro void LspClient.notify(&self, String method, params)
{
	LspNotification{$Typeof(params)} notification = { .jsonrpc = "2.0", .method = method, .params = params };
	(void)self.outbox.push(translator::encode(notification, tmem).copy(mem));
}

fn void LspClient.cancel(&self, LspRequest request)
{
	self.pending[request.ordinal] = 0;
}

<*
 Asks something about a position in `doc`.

 @param [&inout] doc
 @return "False if the server does not know the document"
*>
fn bool LspClient.request_at(&self, LspRequest request, Document* doc, BytePos pos)
{
	if (!self.sync(doc)) return false;
	self.request(request, (TextDocumentPositionParams){ .document.uri = doc.uri, .position = doc.get_lsp_position(pos) });
	return true;
}

<* @param [&inout] doc *>
fn bool LspClient.request_symbols(&self, LspRequest request, Document* doc)
{
	if (!self.sync(doc)) return false;
	self.request(request, (DocumentSymbolParams){ .text_document.uri = doc.uri });
	return true;
}

<*
 Asks to format the lines of the selection, or all of `doc` without one.

 @param [&inout] doc
*>
fn bool LspClient.request_format(&self, Document* doc)
{
	if (!self.sync(doc)) return false;
	FormattingOptions options = { .tab_size = config::settings.tab_size };
	Cursor* cur = doc.primary_cursor();
	if (cur.has_selection())
	{
		// A selection of whole lines ends at the start of the next one.
		BytePos end = cur.sel_end();
		if (end == doc.get_line_start(end)) end--;
		self.request(FORMAT_RANGE, (DocumentRangeFormattingParams){
			.text_document.uri = doc.uri,
			.range = { doc.get_lsp_position(cur.sel_start()), doc.get_lsp_position(end) },
			.options = options
		});
	}
	else
	{
		self.request(FORMAT, (DocumentFormattingParams){ .text_document.uri = doc.uri, .options = options });
	}
	doc.format_id = self.last_id;
	doc.format_version = doc.version;
	return true;
}

<*
 Sends the edits made since the last call, or opens the document if it is new.

 @param [&inout] doc
 @return "False if the server does not know the document"
*>
fn bool LspClient.sync(&self, Document* doc) => @pool()
{
	if (!self.is_ready) return false;
	if (!doc.uri)
	{
		if (!is_c3_file(doc.filepath) || doc.table.len() > MAX_LSP_DOCUMENT_SIZE) return false;
		doc.uri = get_file_uri(doc.filepath).copy(mem);
		doc.version = 1;
		self.notify("textDocument/didOpen", (DidOpenParams){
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
	self.notify("textDocument/didChange", (DidChangeParams){
		.document = { .uri = doc.uri, .version = doc.version },
		.content_changes = changes.array_view()
	});
	doc.clear_pending_edits();
	return true;
}

<* @param [&inout] doc *>
fn void LspClient.did_save(&self, Document* doc) => @pool()
{
	if (self.sync(doc)) self.notify("textDocument/didSave", (DidSaveParams){ .document.uri = doc.uri });
}

<* @param [&inout] doc *>
fn void LspClient.close_document(&self, Document* doc) => @pool()
{
	if (doc.uri && self.is_ready) self.notify("textDocument/didClose", (DidCloseParams){ .document.uri = doc.uri });
	doc.forget_server();
}

fn bool is_c3_file(String path) => path.ends_with(".c3") || path.ends_with(".c3i") || path.ends_with(".c3t");

fn String get_absolute_path(String path) => path.to_absolute_path(tmem) ?? path;

fn String get_file_uri(String path) => uri::from_file_path(tmem, get_absolute_path(path)).to_raw_string(tmem);

<* Handles everything the server sent. *>
fn void Editor.poll_lsp(&self, LayoutMetrics* lm)
{
	if (!self.lsp.is_running) return;
	while (try message = self.lsp.inbox.try_pop()) @pool()
	{
		defer message.free(mem);
		if (!message)
		{
			self.restart_lsp();
			return;
		}
		self.handle_lsp_message(message, lm);
	};
	foreach (&tab : self.tabs) self.lsp.sync(&tab.doc);
}

fn void Editor.start_lsp(&self)
{
	if (catch err = self.lsp.start(self.workspace.root_dir)) self.show_status(string::tformat("C3LS FAILED TO START: %s", err));
}

fn void Editor.restart_lsp(&self)
{
	bool ran_long = platform::get_time() - self.lsp.start_time > MIN_LSP_RESTART_SECONDS;
	self.lsp.stop();
	foreach (&tab : self.tabs) tab.doc.forget_server();
	self.workspace.diagnostics.clear();
	self.show_status(ran_long ? "C3LS CRASHED, RESTARTING" : "C3LS CRASHED");
	if (ran_long) self.start_lsp();
}

fn void Editor.handle_lsp_message(&self, String message, LayoutMetrics* lm)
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
				self.workspace.diagnostics.set(found.params.uri, found.params.diagnostics);
			}
			return;
		case "window/showMessage":
			if (try shown = json::unmarshal(tmem, message, LspNotification{ShowMessageParams})) self.show_status(shown.params.message);
			return;
		default:
			return;
	}

	foreach (request : LspRequest::values)
	{
		if (!envelope.id || self.lsp.pending[request.ordinal] != envelope.id) continue;
		self.lsp.cancel(request);
		switch (request)
		{
			case INITIALIZE:
				self.lsp.is_ready = true;
				self.lsp.notify("initialized", (InitializedParams){});
			case COMPLETION:
				self.show_completion(get_reply{CompletionResult}(message).items);
			case RESOLVE:
				self.autocomplete.set_info(envelope.id, get_reply{CompletionItem}(message).documentation.value);
			case DEFINITION:
				LspLocation[] locations = get_reply{LspLocation[]}(message);
				if (locations) self.goto_location(locations[0], lm);
			case HOVER:
				self.show_hover(get_reply{HoverResult}(message).contents.value);
			case SIGNATURE:
				self.show_signature(get_reply{SignatureHelpResult}(message));
			case OUTLINE:
				self.modal.set_outline(get_reply{DocumentSymbol[]}(message));
				if (self.modal.kind == SYMBOL_OUTLINE) self.modal.update_outline_results(self.active_doc());
			case NEXT_SYMBOL:
				self.modal.set_outline(get_reply{DocumentSymbol[]}(message));
				self.goto_next_symbol(lm);
			case FORMAT:
			case FORMAT_RANGE:
				self.apply_format(envelope.id, get_reply{TextEdit[]}(message), lm);
		}
		return;
	}
}

<* The result of an answer, or an empty one if the request failed. *>
fn Result get_reply(String message) <Result> @private
{
	return json::unmarshal(tmem, message, LspReply{Result}).result ?? {};
}

fn void Editor.goto_location(&self, LspLocation location, LayoutMetrics* lm)
{
	Uri? target = uri::parse(tmem, location.uri);
	if (catch target) return;
	if (!self.open_file(target.path)) return;
	Tab* tab = self.active_tab();
	tab.goto_pos(tab.doc.get_pos_from_lsp(location.range.start), lm);
	self.reset_cursor_blink();
}
