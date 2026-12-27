<* What the editor shows from the language server while typing or pointing: suggestions, signatures and hover. *>
module c3ed;
import std, lsp;

const double HOVER_DELAY = 0.4;
const sz MAX_SUGGESTIONS = 60;
const String NO_SERVER = "NO LANGUAGE SERVER FOR THIS FILE";

<* What a popup shows. *>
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
	foreach_r (i, &item : self.list.items)
	{
		if (item.start == start && starts_with_ignore_case(item.label, prefix)) continue;
		item.free();
		self.list.items.remove_at(i);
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

<* Suggests completions for the word at the cursor. Unless `is_forced`, only once enough of it is typed. *>
fn void Editor.suggest(&self, bool is_forced = false)
{
	Document* doc = self.active_doc();
	PieceTable* table = &doc.table;
	BytePos cursor = doc.primary_cursor().pos;
	BytePos start = get_word_start(table, cursor);
	if (start > 0 && (table.char_at(start - 1) == '@' || table.char_at(start - 1) == '$')) start--;

	bool is_member = start > 0 && table.char_at(start - 1) == '.';
	bool is_scope = start > 1 && table.char_at(start - 1) == ':' && table.char_at(start - 2) == ':';
	bool is_number = table.char_at(start).is_digit();
	if (!is_forced && (is_number || (cursor - start < 2 && !is_member && !is_scope)))
	{
		self.close_suggestions();
		return;
	}

	self.autocomplete.tab_index = self.active_tab_index;
	self.autocomplete.cursor = cursor;
	self.autocomplete.text_len = table.len();
	if (self.lsp.request_at(COMPLETION, doc, cursor))
	{
		self.autocomplete.narrow(start, table.get_slice(start, cursor));
		return;
	}
	self.autocomplete.clear();
	if (cursor > start || is_forced) self.autocomplete.add_words(table, start, cursor);
}

fn void Editor.close_suggestions(&self)
{
	self.lsp.cancel(COMPLETION);
	self.lsp.cancel(RESOLVE);
	self.autocomplete.clear();
}

<* Asks for the documentation of the selected suggestion, unless it is known or on its way. *>
fn void Editor.resolve_suggestion(&self)
{
	if (!self.autocomplete.is_active) return;
	Suggestion* item = self.autocomplete.list.get_selected();
	if (item.is_resolved || !item.data) return;
	int pending = self.lsp.pending[LspRequest.RESOLVE.ordinal];
	if (pending && pending == item.resolve_id) return;
	self.lsp.request(RESOLVE, (CompletionItem){ .label = item.label, .kind = item.kind, .detail = item.detail, .data = item.data });
	item.resolve_id = self.lsp.last_id;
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

 @return "False if it was already typed"
*>
fn bool Editor.accept_suggestion(&self)
{
	Suggestion* item = self.autocomplete.list.get_selected();
	Document* doc = self.active_doc();
	Cursor* cursor = doc.primary_cursor();
	defer self.close_suggestions();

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
	self.snippet.add(stops.array_view(), item.start, doc.table.len(), self.active_tab_index);
	self.goto_next_stop();
	self.request_signature();
	return true;
}

fn void Editor.request_signature(&self)
{
	Document* doc = self.active_doc();
	self.signature.tab_index = self.active_tab_index;
	self.signature.cursor = doc.primary_cursor().pos;
	self.lsp.request_at(SIGNATURE, doc, self.signature.cursor);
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

<* Asks about the word under the mouse once it rests there. *>
fn void Editor.update_hover(&self, LayoutMetrics* lm)
{
	GfxPoint mouse = platform::get_mouse_pos();
	Tab* tab = self.active_tab();
	bool has_moved = mouse != self.hover.mouse;
	self.hover.mouse = mouse;

	BytePos pos = -1;
	BytePos word_start = -1;
	if (self.modal.kind == NONE && !self.mouse_down && lm.editor_rect.contains_point(mouse))
	{
		// The character under the mouse, not the gap next to it.
		pos = tab.get_text_pos({ mouse.x - lm.char_width / 2, mouse.y }, lm);
		if (is_word_char(tab.doc.table.char_at(pos))) word_start = get_word_bounds(&tab.doc.table, pos).start;
	}
	if (word_start != self.hover.word_start)
	{
		self.close_hover();
		self.hover.word_start = word_start;
		self.hover.pos = pos;
		if (has_moved && word_start >= 0) self.hover.due_time = platform::get_time() + HOVER_DELAY;
	}
	if (self.hover.due_time && platform::get_time() >= self.hover.due_time)
	{
		self.hover.due_time = 0;
		self.lsp.request_at(HOVER, &tab.doc, self.hover.pos);
	}
}

<* Updates or closes what is shown after the text or the cursor changed. *>
fn void Editor.update_assist(&self, LayoutMetrics* lm)
{
	Document* doc = self.active_doc();
	BytePos cursor = doc.primary_cursor().pos;
	bool has_modal = self.modal.kind != NONE;

	bool has_suggestions = self.autocomplete.is_active || self.lsp.pending[LspRequest.COMPLETION.ordinal];
	if (has_suggestions && (has_modal || self.autocomplete.tab_index != self.active_tab_index))
	{
		self.close_suggestions();
	}
	else if (has_suggestions && self.autocomplete.cursor != cursor)
	{
		self.autocomplete.text_len != doc.table.len() ? self.suggest() : self.close_suggestions();
	}
	self.resolve_suggestion();

	bool has_signature = self.signature.is_active || self.lsp.pending[LspRequest.SIGNATURE.ordinal];
	if (has_signature && (has_modal || self.signature.tab_index != self.active_tab_index))
	{
		self.close_signature();
	}
	else if (has_signature && self.signature.cursor != cursor)
	{
		self.request_signature();
	}
	bool is_in_snippet = !has_modal && self.snippet.tab_index == self.active_tab_index && self.snippet.contains(cursor, doc.table.len());
	if (!is_in_snippet) self.snippet.stops.clear();
	self.update_hover(lm);
}

fn void Editor.goto_definition(&self)
{
	Document* doc = self.active_doc();
	if (!self.lsp.request_at(DEFINITION, doc, doc.primary_cursor().pos)) self.show_status(NO_SERVER);
}

fn void Editor.format(&self)
{
	if (!self.lsp.request_format(self.active_doc())) self.show_status(NO_SERVER);
}

<* Applies the edits to the document that asked for them, unless it has changed since. *>
fn void Editor.apply_format(&self, int id, TextEdit[] edits, LayoutMetrics* lm)
{
	if (!edits)
	{
		self.show_status("NOTHING FORMATTED");
		return;
	}
	foreach (&tab : self.tabs)
	{
		Document* doc = &tab.doc;
		if (doc.format_id != id) continue;
		if (doc.version != doc.format_version || doc.pending_edits.len() || doc.needs_full_sync) return;
		doc.apply_server_edits(edits);
		tab.ensure_cursor_visible(lm);
		return;
	}
}

fn void Editor.goto_next_symbol(&self, LayoutMetrics* lm)
{
	Tab* tab = self.active_tab();
	if (!self.modal.outline.len()) return;
	int line = tab.doc.get_line(tab.doc.primary_cursor().pos);
	OutlineItem* target = &self.modal.outline[0];
	foreach (&item : self.modal.outline)
	{
		if (item.position.line <= line) continue;
		target = item;
		break;
	}
	tab.goto_pos(tab.doc.get_pos_from_lsp(target.position), lm);
	self.reset_cursor_blink();
}
