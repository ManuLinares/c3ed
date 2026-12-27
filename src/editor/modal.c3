module c3ed;
import std, lsp;

enum ModalKind : (bool is_search, bool has_list, bool is_question)
{
	NONE                { false, false, false },
	FIND                { true, false, false },
	REPLACE             { true, false, false },
	GLOBAL_GREP         { false, true, false },
	QUICK_OPEN          { false, true, false },
	GOTO_LINE           { false, false, false },
	SYMBOL_OUTLINE      { false, true, false },
	SHORTCUTS           { false, true, false },
	SAVE_AS             { false, false, false },
	RENAME              { false, false, false },
	CONFIRM_EXIT        { false, false, true },
	CONFIRM_CLOSE_TAB   { false, false, true },
	CONFIRM_DISK_RELOAD { false, false, true }
}

enum HoverTarget
{
	NONE,
	CASE_TOGGLE,
	YES,
	NO,
	CANCEL,
	PANEL_BUTTON
}

<* In the order on screen. *>
const HoverTarget[*] QUESTION_BUTTONS = { YES, NO, CANCEL };

struct PickerItem
{
	String label;
	String target_path;
	int line;
	int col;
	<* The keys of `command`. *>
	String keys;
	EditorCommand command;
}

fn void PickerItem.free(&self)
{
	self.label.free(mem);
	self.target_path.free(mem);
	self.keys.free(mem);
}

struct OutlineItem
{
	String name;
	SymbolKind kind;
	LspPosition position;
}

struct ScoredPickerItem
{
	PickerItem item;
	int score;
}

const sz MAX_MATCH_MARKS = 30000;
const sz MAX_GREP_MATCHES = 500;
const int MAX_GREP_LINE_LEN = 120;

struct ModalState
{
	ModalKind kind;
	TextInputWidget input;
	TextInputWidget replace_input;
	int focus_field;
	String old_name;

	bool search_case_sensitive;
	sz cached_match_count;
	List{int} cached_match_lines;

	ListPickerWidget{PickerItem} picker;
	List{OutlineItem} outline;

	HoverTarget hover;
	<* The button Enter presses. *>
	HoverTarget choice;
	double grep_due_time;
	bool grep_dirty;
}

fn void ModalState.init(&self)
{
	*self = {};
	self.input.buffer.init(mem);
	self.replace_input.buffer.init(mem);
	self.cached_match_lines.init(mem, 64);
	self.picker.items.init(mem, 32);
	self.outline.init(mem);
}

fn void ModalState.free(&self)
{
	self.input.buffer.free();
	self.replace_input.buffer.free();
	self.cached_match_lines.free();
	self.clear_picker();
	self.picker.items.free();
	self.clear_outline();
	self.outline.free();
	self.old_name.free(mem);
}

fn void ModalState.set_old_name(&self, String name)
{
	self.old_name.free(mem);
	self.old_name = name.copy(mem);
}

fn void ModalState.ask(&self, ModalKind kind, HoverTarget choice)
{
	self.kind = kind;
	self.choice = choice;
}

<* Selects the next button, or the previous one if `step` is -1. *>
fn void ModalState.move_choice(&self, int step)
{
	int count = QUESTION_BUTTONS.len;
	int index = step > 0 ? -1 : count;
	foreach (int idx, button : QUESTION_BUTTONS)
	{
		if (button == self.choice) index = idx;
	}
	self.choice = QUESTION_BUTTONS[(index + step + count) % count];
}

fn void ModalState.close(&self) => self.kind = NONE;

fn TextInputWidget* ModalState.active_input(&self)
{
	return self.kind == REPLACE && self.focus_field == 1 ? &self.replace_input : &self.input;
}

fn String ModalState.get_case_label(&self) => self.search_case_sensitive ? "[Alt+C Aa:ON]" : "[Alt+C Aa:OFF]";

<* If the letters of `pattern` are in `text` in the same order. *>
fn bool fuzzy_match(String text, String pattern)
{
	StringIterator letters = pattern.iterator();
	sz start = 0;
	while (try letters.next())
	{
		String letter = pattern[start..letters.current - 1];
		start = letters.current;
		sz? found = text.index_of(letter);
		if (catch found) return false;
		text = text[found + letter.len..];
	}
	return true;
}

<* The score for how `query` is in `text`: all of it, its start, a part of it or letters of it. 0 if it is not. *>
fn int score_match(String text, String query, int whole, int start, int part, int letters)
{
	switch
	{
		case text == query:            return whole;
		case text.starts_with(query):  return start;
		case text.contains(query):     return part;
		case fuzzy_match(text, query): return letters;
		default:                       return 0;
	}
}

<* How well a path fits what was typed, which is in lower case, or 0. *>
fn int score_quick_open_match(String filepath, String query)
{
	if (!query) return 1;
	String path = filepath.to_lower_tcopy();
	String base = path.file_tbasename() ?? path;
	int score = max(1, 100 - (int)path.len);

	if (!query.contains_char(' '))
	{
		int name_fit = score_match(base, query, whole: 10000, start: 6000, part: 4000, letters: 800);
		int path_fit = score_match(path, query, whole: 9000, start: 2500, part: 1500, letters: 200);
		int fit = max(name_fit, path_fit);
		if (!fit) return 0;
		bool is_stem = base.starts_with(query) && base.rindex_of_char('.') ?? -1 == query.len;
		return score + fit + (is_stem ? 3000 : 0);
	}

	Splitter tokens = query.tokenize(" ");
	while (try token = tokens.next())
	{
		int name_fit = score_match(base, token, whole: 3000, start: 1500, part: 1000, letters: 200);
		int path_fit = score_match(path, token, whole: 500, start: 500, part: 500, letters: 50);
		int fit = max(name_fit, path_fit);
		if (!fit) return 0;
		score += fit;
	}
	return score;
}

<* How well a line fits what was typed, or 0. Both are in lower case. *>
fn int score_grep_match(String line, String query)
{
	if (line.contains(query)) return 1000;
	if (!query.contains_char(' ')) return fuzzy_match(line, query) ? 200 : 0;

	Splitter tokens = query.tokenize(" ");
	int score = 0;
	while (try token = tokens.next())
	{
		switch
		{
			case line.contains(token):     score += 300;
			case fuzzy_match(line, token): score += 50;
			default:                       return 0;
		}
	}
	return score;
}

fn void ModalState.update_cached_search_matches(&self, Document* doc) => @pool()
{
	BytePos[] matches = doc.table.find_all(self.input.view(), self.search_case_sensitive);
	self.cached_match_count = matches.len;
	self.cached_match_lines.clear();
	foreach (pos : matches[:min(matches.len, MAX_MATCH_MARKS)]) self.cached_match_lines.push(doc.get_line(pos));
}

<*
 Selects the first match at or after `from`, going around the end of the document.

 @param [&in] modal
*>
fn void find_from(ModalState* modal, Tab* tab, BytePos from, LayoutMetrics* lm)
{
	String query = modal.input.view();
	BytePos? found = tab.doc.table.find_forward(from, query, modal.search_case_sensitive);
	if (catch found) found = tab.doc.table.find_forward(0, query, modal.search_case_sensitive);
	if (try found) tab.select_match(found, query.len, lm);
}

<*
 Selects the match at the cursor or the next one.

 @param [&in] modal
*>
fn void find_from_current(ModalState* modal, Tab* tab, LayoutMetrics* lm)
{
	find_from(modal, tab, tab.doc.primary_cursor().sel_start(), lm);
}

<* Selects the next match, or the previous one, going around the end of the document. *>
fn void find_next(ModalState* modal, Tab* tab, LayoutMetrics* lm, bool reverse = false)
{
	Document* doc = &tab.doc;
	if (!reverse)
	{
		find_from(modal, tab, doc.primary_cursor().sel_end(), lm);
		return;
	}
	String query = modal.input.view();
	BytePos? found = doc.table.find_backward(doc.primary_cursor().sel_start() - 1, query, modal.search_case_sensitive);
	if (catch found) found = doc.table.find_backward(doc.table.len(), query, modal.search_case_sensitive);
	if (try found) tab.select_match(found, query.len, lm);
}

<* Replaces the selection if it is a match, then selects the next match. *>
fn void replace_next(ModalState* modal, Tab* tab, LayoutMetrics* lm)
{
	Document* doc = &tab.doc;
	String query = modal.input.view();
	if (!query) return;
	Cursor* cur = doc.primary_cursor();
	String selected = doc.table.get_slice(cur.sel_start(), cur.sel_end());
	if (is_same_text(selected, query, modal.search_case_sensitive))
	{
		doc.@transaction()
		{
			doc.edit_at_cursor(cur, cur.sel_start(), cur.sel_end(), modal.replace_input.view());
		};
	}
	find_next(modal, tab, lm);
	modal.update_cached_search_matches(doc);
}

fn void replace_all(ModalState* modal, Tab* tab, LayoutMetrics* lm) => @pool()
{
	Document* doc = &tab.doc;
	String query = modal.input.view();
	BytePos[] matches = doc.table.find_all(query, modal.search_case_sensitive);
	if (!matches) return;

	String text = doc.table.get_text();
	DString replaced;
	replaced.tinit();
	BytePos last_end = matches[0];
	foreach (pos : matches)
	{
		replaced.append(text[last_end:pos - last_end]);
		replaced.append(modal.replace_input.view());
		last_end = pos + query.len;
	}

	doc.@transaction()
	{
		doc.edit(matches[0], last_end, replaced.str_view());
		Cursor* cur = doc.primary_cursor();
		cur.move_to(cur.pos);
	};
	modal.update_cached_search_matches(doc);
	tab.ensure_cursor_visible(lm);
}

fn void ModalState.clear_picker(&self)
{
	foreach (&item : self.picker.items) item.free();
	self.picker.clear();
}

<*
 Fills the picker with the `max_items` best candidates.

 @param [&inout] candidates
*>
fn void ModalState.show_best(&self, List{ScoredPickerItem}* candidates, sz max_items)
{
	sort::quicksort(candidates, fn int (ScoredPickerItem a, ScoredPickerItem b)
	{
		if (a.score != b.score) return b.score - a.score;
		if (a.item.target_path == b.item.target_path)
		{
			if (a.item.line != b.item.line) return a.item.line - b.item.line;
			if (a.item.col != b.item.col) return a.item.col - b.item.col;
		}
		return a.item.label.compare_to(b.item.label);
	});
	foreach (&candidate : candidates.array_view()[:min(candidates.len(), max_items)])
	{
		PickerItem* item = &candidate.item;
		self.picker.items.push({
			.label = item.label.copy(mem),
			.target_path = item.target_path.copy(mem),
			.line = item.line,
			.col = item.col,
			.keys = item.keys.copy(mem),
			.command = item.command
		});
	}
}

<*
 Shows the entries of the directory that `query` starts with.

 @return "False if none fits the rest of `query`"
*>
fn bool show_directory(ModalState* modal, String query)
{
	String directory = string::tformat("%s/", query);
	String filter;
	if (try slash = query.rindex_of_char('/') ?? query.rindex_of_char('\\'))
	{
		directory = query[..slash];
		filter = query[slash + 1..].to_lower_tcopy();
	}
	String resolved = resolve_path_string(directory);
	PathList? entries = path::ls(tmem, (Path)resolved, no_symlinks: true);
	if (catch entries) return false;

	List{ScoredPickerItem} candidates;
	candidates.tinit(entries.len());
	foreach (entry : entries)
	{
		String name = entry;
		if (is_ignored_name(name)) continue;
		bool is_directory = file::is_dir(string::tformat("%s%s", resolved, name));
		if (!is_directory && is_binary_file(name)) continue;

		String lower = name.to_lower_tcopy();
		int score = filter ? score_match(lower, filter, whole: 10000, start: 5000, part: 2000, letters: 500) : 1000;
		if (!score) continue;
		if (is_directory) score += 500;
		String shown = string::tformat("%s%s%s", directory, name, is_directory ? "/" : "");
		candidates.push({ { .label = shown, .target_path = shown }, score });
	}
	modal.show_best(&candidates, max_items: 100);
	return candidates.len() > 0;
}

fn void update_quick_open_results(ModalState* modal, Workspace* workspace) => @pool()
{
	modal.clear_picker();
	String query = modal.input.view().trim();
	bool is_path = query.starts_with("~") || query.starts_with(".") || query.contains_char('/') || query.contains_char('\\');
	if (is_path && show_directory(modal, query)) return;

	ensure_files(workspace);
	query = query.to_lower_tcopy();
	List{ScoredPickerItem} candidates;
	candidates.tinit(workspace.files.len());
	foreach (filepath : workspace.files)
	{
		int score = score_quick_open_match(filepath, query);
		if (score) candidates.push({ { .label = filepath, .target_path = filepath }, score });
	}
	modal.show_best(&candidates, max_items: 100);
}

fn void update_grep_results(ModalState* modal, Workspace* workspace) => @pool()
{
	modal.clear_picker();
	String query = modal.input.view().to_lower_tcopy();
	if (!query) return;

	ensure_files(workspace);
	List{ScoredPickerItem} candidates;
	candidates.tinit(MAX_GREP_MATCHES);
	foreach (filepath : workspace.files)
	{
		if (candidates.len() == MAX_GREP_MATCHES) break;
		add_grep_matches(&candidates, filepath, query);
	}
	modal.show_best(&candidates, max_items: 200);
}

<* The content of a file in `mem`, unless its start looks binary. *>
fn String? load_text_file(String filepath) @local
{
	File file = file::open(filepath, "rb")!;
	defer (void)file.close();
	char[1024] start;
	sz len = file.read(&start)!;
	if (((String)start[:len]).contains_char(0)) return NOT_FOUND~;
	return (String)file::load(mem, filepath);
}

fn void add_grep_matches(List{ScoredPickerItem}* candidates, String filepath, String query) @local
{
	String? text = load_text_file(filepath);
	if (catch text) return;
	defer text.free(mem);
	String lower = text.to_lower_copy(mem);
	defer lower.free(mem);

	Splitter lines = lower.tokenize_all("\n");
	for (int line = 1; candidates.len() < MAX_GREP_MATCHES; line++)
	{
		String? lower_line = lines.next();
		if (catch lower_line) return;
		int score = score_grep_match(lower_line, query);
		if (!score) continue;
		String shown = text[lower_line.ptr - lower.ptr:lower_line.len].trim();
		String label = string::tformat("%s:%d: %s", filepath, line, shown[:get_char_offset(shown, MAX_GREP_LINE_LEN)]);
		candidates.push({ { .label = label, .target_path = filepath, .line = line }, score });
	}
}

fn void ModalState.clear_outline(&self)
{
	foreach (&item : self.outline) item.name.free(mem);
	self.outline.clear();
}

<* Keeps the symbols and their children in document order. *>
fn void ModalState.set_outline(&self, DocumentSymbol[] symbols)
{
	self.clear_outline();
	self.add_to_outline(symbols);
	sort::quicksort(&self.outline, fn int (OutlineItem a, OutlineItem b)
	{
		if (a.position.line != b.position.line) return (int)(a.position.line - b.position.line);
		return (int)(a.position.character - b.position.character);
	});
}

fn void ModalState.add_to_outline(&self, DocumentSymbol[] symbols)
{
	foreach (&symbol : symbols)
	{
		self.outline.push({ .name = symbol.name.copy(mem), .kind = symbol.kind, .position = symbol.selection_range.start });
		self.add_to_outline(symbol.children);
	}
}

<* Lists the commands whose name or keys fit what was typed. *>
fn void ModalState.update_shortcut_results(&self) => @pool()
{
	self.clear_picker();
	String query = self.input.view().trim().to_lower_tcopy();
	List{ScoredPickerItem} candidates;
	candidates.tinit(EditorCommand::len);
	foreach (command : EditorCommand::values)
	{
		if (command == NONE) continue;
		String keys = config::get_shortcut_text(command);
		int title_fit = score_match(command.title.to_lower_tcopy(), query, whole: 1000, start: 500, part: 200, letters: 50);
		int keys_fit = score_match(keys.to_lower_tcopy(), query, whole: 1000, start: 400, part: 300, letters: 0);
		int score = max(title_fit, keys_fit);
		if (score) candidates.push({ { .label = command.title, .keys = keys, .command = command }, score });
	}
	self.show_best(&candidates, max_items: EditorCommand::len);
}

fn String get_symbol_tag(SymbolKind kind) @private
{
	switch (kind)
	{
		case MODULE:     return "[module]";
		case FUNCTION:   return "[fn]";
		case METHOD:     return "[method]";
		case STRUCT:     return "[struct]";
		case INTERFACE:  return "[interface]";
		case ENUM:       return "[enum]";
		case ENUMMEMBER: return "[value]";
		case CONSTANT:   return "[const]";
		case FIELD:      return "[field]";
		case VARIABLE:   return "[var]";
		default:         return "[type]";
	}
}

fn void ModalState.update_outline_results(&self, Document* doc) => @pool()
{
	self.clear_picker();
	String query = self.input.view().to_lower_tcopy();
	List{ScoredPickerItem} candidates;
	candidates.tinit(self.outline.len());

	foreach (&symbol : self.outline)
	{
		String name = symbol.name.to_lower_tcopy();
		int score = score_match(name, query, whole: 1000, start: 500, part: 200, letters: 50);
		if (!score) continue;
		int line = (int)symbol.position.line + 1;
		candidates.push({ {
			.label = string::tformat("%s %s (Line %d)", get_symbol_tag(symbol.kind), symbol.name, line),
			.target_path = doc.filepath,
			.line = line,
			.col = doc.get_col(doc.get_pos_from_lsp(symbol.position)) + 1
		}, score });
	}
	self.show_best(&candidates, max_items: 100);
}
