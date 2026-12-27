<* What the editor shows from the language server while typing or pointing: suggestions, signatures and hover. *>
module c3ed;
import std, lsp;

const double HOVER_DELAY = 0.4;
const sz MAX_SUGGESTIONS = 60;
const String NO_SERVER = "NO LANGUAGE SERVER FOR THIS FILE";

struct PopupText
{
	String text;
	<* Of every byte in `text`. *>
	TokenType[] tokens;
}

fn void PopupText.free(&self)
{
	self.text.free(mem);
	alloc::free(mem, self.tokens.ptr);
	*self = {};
}

struct Suggestion
{
	String label;
	String text;
	<* The signature or the type. *>
	String detail;
	<* What the server finds its documentation by. *>
	String data;
	<* The declaration and the documentation, once the server sent them. *>
	PopupText info;
	bool is_resolved;
	<* The last request for `info`. *>
	int resolve_id;
	CompletionItemKind kind;
	bool is_snippet;
	<* Where the text it replaces starts. It ends at the cursor. *>
	BytePos start;
}

fn void Suggestion.free(&self)
{
	self.label.free(mem);
	self.text.free(mem);
	self.detail.free(mem);
	self.data.free(mem);
	self.info.free();
}

struct Autocomplete
{
	ListPickerWidget{Suggestion} list;
	bool is_active;
	<* The text and cursor the suggestions are for. *>
	int tab_index;
	BytePos cursor;
	sz text_len;
}

fn void Autocomplete.init(&self)
{
	self.list.items.init(mem, 32);
	self.list.visible_rows = config::LAYOUT_METRICS.popup_max_rows;
}

fn void Autocomplete.free(&self)
{
	self.clear();
	self.list.items.free();
}

fn void Autocomplete.clear(&self)
{
	foreach (&item : self.list.items) item.free();
	self.list.clear();
	self.is_active = false;
}

fn void Autocomplete.add(&self, Suggestion item)
{
	self.list.items.push({
		.label = item.label.copy(mem),
		.text = item.text.copy(mem),
		.detail = item.detail.copy(mem),
		.data = item.data.copy(mem),
		.kind = item.kind,
		.is_snippet = item.is_snippet,
		.start = item.start
	});
	self.is_active = true;
}

<* Drops the suggestions that no longer fit what was typed. *>
fn void Autocomplete.narrow(&self, BytePos start, String prefix)
{
	foreach_r (idx, &item : self.list.items)
	{
		if (item.start == start && starts_with_ignore_case(item.label, prefix)) continue;
		item.free();
		self.list.items.remove_at(idx);
	}
	self.is_active = self.list.items.len() > 0;
	self.list.ensure_visible();
}

fn bool starts_with_ignore_case(String text, String prefix) @private
{
	return text.len >= prefix.len && is_same_text(text[:prefix.len], prefix, case_sensitive: false);
}

<* How well `name` fits what was typed, from 0 to 3. *>
fn int get_match_rank(String name, String typed) @private
{
	if (name == typed) return 3;
	if (name.starts_with(typed)) return 2;
	return starts_with_ignore_case(name, typed) ? 1 : 0;
}

<*
 Suggests words of the text around the cursor, for files without a language server.

 @param [&in] table
*>
fn void Autocomplete.add_words(&self, PieceTable* table, BytePos start, BytePos cursor)
{
	const sz WINDOW = 32 * 1024;
	String prefix = table.get_slice(start, cursor);
	BytePos window_start = max(0, cursor - WINDOW);
	String text = table.get_slice(window_start, cursor + WINDOW);

	HashSet{String} seen;
	seen.tinit();
	sz pos = 0;
	while (try word = next_word(text, &pos) && self.list.items.len() < MAX_SUGGESTIONS)
	{
		bool is_at_cursor = window_start + pos >= cursor && window_start + pos - word.len <= cursor;
		if (is_at_cursor || word.len < 2 || word[0].is_digit() || !starts_with_ignore_case(word, prefix)) continue;
		if (seen.add(word)) self.add({ .label = word, .text = word, .kind = TEXT, .start = start });
	}
}

struct SignaturePopup
{
	String label;
	<* The parameter being typed, a part of `label`. *>
	String parameter;
	bool is_active;
	int tab_index;
	BytePos cursor;
}

fn void SignaturePopup.clear(&self)
{
	self.label.free(mem);
	*self = {};
}

const String POPUP_TAB = "    ";

<* Text for a popup, with the token type of every byte. Tabs become spaces. *>
struct CodeText
{
	DString text;
	List{TokenType} tokens;
}

fn void CodeText.tinit(&self)
{
	self.text.tinit();
	self.tokens.tinit();
}

fn void CodeText.add(&self, String text)
{
	text = text.treplace("\t", POPUP_TAB);
	self.text.append(text);
	self.tokens.push_all(mem::temp_array(TokenType, text.len));
}

fn void CodeText.add_line(&self, String text)
{
	if (self.text.len()) self.add("\n");
	self.add(text);
}

fn void CodeText.add_code(&self, String code)
{
	code = code.treplace("\t", POPUP_TAB);
	TokenType[] tokens = mem::talloc_array(TokenType, code.len);
	syntax::get_types(code, tokens);
	self.add_tokens(code, tokens);
}

fn void CodeText.add_tokens(&self, String text, TokenType[] tokens)
{
	self.text.append(text);
	self.tokens.push_all(tokens);
}

<* A copy in `mem`. *>
fn PopupText CodeText.to_popup(&self) => { self.text.copy_str(mem), alloc::clone_slice(mem, self.tokens.array_view()) };

struct HoverPopup
{
	PopupText info;
	<* The start of the word under the mouse, or -1. *>
	BytePos word_start;
	BytePos pos;
	GfxPoint mouse;
	<* When to ask about it, or 0. *>
	double due_time;
}

fn void HoverPopup.clear(&self)
{
	self.info.free();
	self.due_time = 0;
}

<*
 Suggests completions for the word at the cursor. Unless `is_forced`, only once enough of it is typed.

 @param [&inout] editor
*>
fn void suggest(Editor* editor, bool is_forced = false)
{
	Document* doc = editor.active_doc();
	PieceTable* table = &doc.table;
	BytePos cursor = doc.primary_cursor().pos;
	BytePos start = get_word_start(table, cursor);
	if (start > 0 && (table.char_at(start - 1) == '@' || table.char_at(start - 1) == '$')) start--;

	bool is_member = start > 0 && table.char_at(start - 1) == '.';
	bool is_scope = start > 1 && table.char_at(start - 1) == ':' && table.char_at(start - 2) == ':';
	bool is_number = table.char_at(start).is_digit();
	if (!is_forced && (is_number || (cursor - start < 2 && !is_member && !is_scope)))
	{
		editor.close_suggestions();
		return;
	}

	editor.autocomplete.tab_index = editor.active_tab_index;
	editor.autocomplete.cursor = cursor;
	editor.autocomplete.text_len = table.len();
	if (request_at(&editor.lsp, COMPLETION, doc, cursor))
	{
		editor.autocomplete.narrow(start, table.get_slice(start, cursor));
		return;
	}
	editor.autocomplete.clear();
	if (cursor > start || is_forced) editor.autocomplete.add_words(table, start, cursor);
}

fn void Editor.close_suggestions(&self)
{
	self.lsp.cancel(COMPLETION);
	self.lsp.cancel(RESOLVE);
	self.autocomplete.clear();
}

<*
 Asks for the documentation of the selected suggestion, unless it is known or on its way.

 @param [&inout] editor
*>
fn void resolve_suggestion(Editor* editor)
{
	if (!editor.autocomplete.is_active) return;
	Suggestion* item = editor.autocomplete.list.get_selected();
	if (item.is_resolved || !item.data) return;
	int pending = editor.lsp.pending[LspRequest.RESOLVE.ordinal];
	if (pending && pending == item.resolve_id) return;
	send_request(&editor.lsp, RESOLVE, (CompletionItem){ .label = item.label, .kind = item.kind, .detail = item.detail, .data = item.data });
	item.resolve_id = editor.lsp.last_id;
}

fn void Autocomplete.set_info(&self, int resolve_id, String markdown)
{
	foreach (&item : self.list.items)
	{
		if (item.resolve_id != resolve_id) continue;
		CodeText text;
		text.tinit();
		text.add_markdown(markdown);
		item.info = text.to_popup();
		item.is_resolved = true;
		return;
	}
}

fn void Editor.show_completion(&self, CompletionItem[] items)
{
	Document* doc = self.active_doc();
	BytePos cursor = self.autocomplete.cursor;
	BytePos word_start = get_word_start(&doc.table, cursor);
	String prefix = doc.table.get_slice(word_start, cursor);
	sort::quicksort(items, fn int (CompletionItem a, CompletionItem b, String typed)
	{
		int rank = get_match_rank(b.filterText ?: b.label, typed) - get_match_rank(a.filterText ?: a.label, typed);
		return rank ?: a.sortText.compare_to(b.sortText);
	}, prefix);

	self.autocomplete.clear();
	foreach (&item : items[:min(items.len, MAX_SUGGESTIONS)])
	{
		self.autocomplete.add({
			.label = item.label,
			.text = item.textEdit ? item.textEdit.newText : item.insertText ?: item.label,
			.detail = item.detail,
			.data = item.data,
			.kind = item.kind,
			.is_snippet = item.insertTextFormat == SNIPPET,
			.start = item.textEdit ? doc.get_pos_from_lsp(item.textEdit.range.start) : word_start
		});
	}
}

<*
 Puts the selected suggestion in the text.

 @param [&inout] editor
 @return "False if it was already typed"
*>
fn bool accept_suggestion(Editor* editor)
{
	Suggestion* item = editor.autocomplete.list.get_selected();
	Document* doc = editor.active_doc();
	Cursor* cursor = doc.primary_cursor();
	defer editor.close_suggestions();

	List{SnippetStop} stops;
	stops.tinit();
	String text = item.text;
	if (item.is_snippet) text = expand_snippet(text, doc.get_indent(item.start), &stops);
	if (doc.table.get_slice(item.start, cursor.pos) == text) return false;

	doc.@transaction()
	{
		doc.replace_texts({ { item.start, cursor.pos, text } });
		cursor.move_to(item.start + text.len);
	};
	if (!stops.len()) return true;

	bool has_final_stop = stops[^1].number == 0;
	if (!has_final_stop) stops.push({ .start = text.len });
	editor.snippet.add(stops.array_view(), item.start, doc.table.len(), editor.active_tab_index);
	editor.goto_next_stop();
	request_signature(editor);
	return true;
}

fn void request_signature(Editor* editor)
{
	Document* doc = editor.active_doc();
	editor.signature.tab_index = editor.active_tab_index;
	editor.signature.cursor = doc.primary_cursor().pos;
	request_at(&editor.lsp, SIGNATURE, doc, editor.signature.cursor);
}

fn void Editor.close_signature(&self)
{
	self.lsp.cancel(SIGNATURE);
	self.signature.clear();
}

fn void Editor.show_signature(&self, SignatureHelpResult help)
{
	int tab_index = self.signature.tab_index;
	BytePos cursor = self.signature.cursor;
	self.signature.clear();
	if (!help.signatures) return;
	SignatureInformation* shown = &help.signatures[min(help.activeSignature, help.signatures.len - 1)];
	String label = shown.label.copy(mem);
	self.signature = { .label = label, .is_active = true, .tab_index = tab_index, .cursor = cursor };
	if (help.activeParameter >= shown.parameters.len) return;
	String parameter = shown.parameters[help.activeParameter].label;
	if (try start = label.index_of(parameter)) self.signature.parameter = label[start:parameter.len];
}

fn void Editor.show_hover(&self, String markdown)
{
	Document* doc = self.active_doc();
	CodeText text;
	text.tinit();
	foreach (&diagnostic : self.workspace.diagnostics.items)
	{
		if (!diagnostic.is_at(doc, self.hover.pos)) continue;
		text.add_line(diagnostic.message);
	}
	text.add_markdown(markdown);
	self.hover.clear();
	if (text.text.len()) self.hover.info = text.to_popup();
}

fn void Editor.close_hover(&self)
{
	self.lsp.cancel(HOVER);
	self.hover.clear();
}

<*
 Asks about the word under the mouse once it rests there.

 @param [&inout] editor
*>
fn void update_hover(Editor* editor, LayoutMetrics* lm)
{
	GfxPoint mouse = platform::get_mouse_pos();
	Tab* tab = editor.active_tab();
	bool has_moved = mouse != editor.hover.mouse;
	editor.hover.mouse = mouse;

	BytePos pos = -1;
	BytePos word_start = -1;
	if (editor.modal.kind == NONE && !editor.mouse_down && lm.editor_rect.contains_point(mouse))
	{
		// The character under the mouse.
		pos = tab.get_text_pos({ mouse.x - lm.char_width / 2, mouse.y }, lm);
		if (is_word_char(tab.doc.table.char_at(pos))) word_start = get_word_bounds(&tab.doc.table, pos).start;
	}
	if (word_start != editor.hover.word_start)
	{
		editor.close_hover();
		editor.hover.word_start = word_start;
		editor.hover.pos = pos;
		if (has_moved && word_start >= 0) editor.hover.due_time = platform::get_time() + HOVER_DELAY;
	}
	if (editor.hover.due_time && platform::get_time() >= editor.hover.due_time)
	{
		editor.hover.due_time = 0;
		request_at(&editor.lsp, HOVER, &tab.doc, editor.hover.pos);
	}
}

<*
 Updates or closes what is shown after the text or the cursor changed.

 @param [&inout] editor
*>
fn void update_assist(Editor* editor, LayoutMetrics* lm)
{
	Document* doc = editor.active_doc();
	BytePos cursor = doc.primary_cursor().pos;
	bool has_modal = editor.modal.kind != NONE;

	bool has_suggestions = editor.autocomplete.is_active || editor.lsp.pending[LspRequest.COMPLETION.ordinal];
	bool has_moved = editor.autocomplete.cursor != cursor;
	bool has_typed = has_moved && editor.autocomplete.text_len != doc.table.len();
	if (has_suggestions && (has_modal || editor.autocomplete.tab_index != editor.active_tab_index || (has_moved && !has_typed)))
	{
		editor.close_suggestions();
	}
	else if (has_suggestions && has_typed)
	{
		suggest(editor);
	}
	resolve_suggestion(editor);

	bool has_signature = editor.signature.is_active || editor.lsp.pending[LspRequest.SIGNATURE.ordinal];
	if (has_signature && (has_modal || editor.signature.tab_index != editor.active_tab_index))
	{
		editor.close_signature();
	}
	else if (has_signature && editor.signature.cursor != cursor)
	{
		request_signature(editor);
	}
	bool is_in_snippet = !has_modal && editor.snippet.tab_index == editor.active_tab_index && editor.snippet.contains(cursor, doc.table.len());
	if (!is_in_snippet) editor.snippet.stops.clear();
	update_hover(editor, lm);
}

fn void goto_definition(Editor* editor)
{
	Document* doc = editor.active_doc();
	if (!request_at(&editor.lsp, DEFINITION, doc, doc.primary_cursor().pos)) editor.show_status(NO_SERVER);
}

fn void format_active_doc(Editor* editor)
{
	if (!request_format(&editor.lsp, editor.active_doc())) editor.show_status(NO_SERVER);
}

<* Applies the edits to the document that asked for them, unless it has changed since. *>
fn void apply_format(Editor* editor, int id, TextEdit[] edits, LayoutMetrics* lm)
{
	if (!edits)
	{
		editor.show_status("NOTHING FORMATTED");
		return;
	}
	foreach (&tab : editor.tabs)
	{
		Document* doc = &tab.doc;
		if (doc.format_id != id) continue;
		if (doc.version != doc.format_version || doc.pending_edits.len() || doc.needs_full_sync) return;
		doc.apply_server_edits(edits);
		tab.ensure_cursor_visible(lm);
		return;
	}
}

fn void goto_next_symbol(Editor* editor, LayoutMetrics* lm)
{
	Tab* tab = editor.active_tab();
	if (!editor.modal.outline.len()) return;
	int line = tab.doc.get_line(tab.doc.primary_cursor().pos);
	OutlineItem* target = &editor.modal.outline[0];
	foreach (&item : editor.modal.outline)
	{
		if (item.position.line <= line) continue;
		target = item;
		break;
	}
	tab.goto_pos(tab.doc.get_pos_from_lsp(target.position), lm);
	editor.reset_cursor_blink();
}
