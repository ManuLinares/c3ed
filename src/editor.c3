module c3ed;
import std;

enum PendingSaveAction : char
{
	NONE,
	RUN_FILE,
	COMPILE_FILE
}

const sz MAX_TERMINAL_LINES = 1000;

struct TerminalPanel
{
	bool is_open;
	List{String} lines;
	<* The last line on screen. *>
	int scroll_line;
	bool auto_scroll;

	bool selecting;
	LineCol sel_start;
	LineCol sel_end;
}

fn void TerminalPanel.init(&self)
{
	*self = { .auto_scroll = true };
	self.lines.init(mem, 128);
}

fn void TerminalPanel.free(&self)
{
	foreach (line : self.lines) line.free(mem);
	self.lines.free();
}

fn bool TerminalPanel.has_selection(&self)
{
	return self.sel_start.line != self.sel_end.line || self.sel_start.col != self.sel_end.col;
}

<* Where the selection starts and ends in the text, whichever way it was dragged. *>
fn LineCol[2] TerminalPanel.get_selection(&self)
{
	LineCol anchor = self.sel_start;
	LineCol head = self.sel_end;
	bool is_forward = anchor.line < head.line || (anchor.line == head.line && anchor.col <= head.col);
	return is_forward ? { anchor, head } : { head, anchor };
}

fn int TerminalPanel.get_last_line(&self) => max(0, (int)self.lines.len() - 1);

<* The first line on screen, when `rows` lines fit. *>
fn int TerminalPanel.get_first_visible_line(&self, int rows)
{
	return math::clamp(self.scroll_line - rows + 1, 0, max(0, (int)self.lines.len() - rows));
}

<*
 The line and column under `point`.

 @param [&in] lm
*>
fn LineCol TerminalPanel.get_line_col(&self, GfxPoint point, LayoutMetrics* lm)
{
	GfxPoint offset = point - lm.terminal_text;
	return {
		.line = self.get_first_visible_line(lm.terminal_rows) + offset.y / lm.line_height,
		.col = max(0, offset.x / lm.char_width)
	};
}

fn void TerminalPanel.finish_selection(&self)
{
	if (!self.selecting) return;
	self.selecting = false;
	String text = self.get_selected_text();
	if (text) platform::set_clipboard(text);
}

fn void TerminalPanel.append_line(&self, String text)
{
	self.lines.push(text.copy(mem));
	if (self.lines.len() > MAX_TERMINAL_LINES) self.lines.pop_first()!!.free(mem);
	if (self.auto_scroll) self.scroll_line = self.get_last_line();
}

<* The part of `line` that is selected, or nothing. *>
fn String TerminalPanel.get_selected_part(&self, int line)
{
	LineCol[2] selection = self.get_selection();
	if (line < selection[0].line || line > selection[1].line) return "";
	String text = self.lines[line];
	sz start = line == selection[0].line ? get_char_offset(text, selection[0].col) : 0;
	sz end = line == selection[1].line ? get_char_offset(text, selection[1].col) : text.len;
	return text[start:end - start];
}

<* Where the character number `index` of `text` starts. *>
fn sz get_char_offset(String text, int index)
{
	sz offset = 0;
	for (; index > 0 && offset < text.len; index--)
	{
		offset++;
		while (offset < text.len && conv::is_cont(text[offset])) offset++;
	}
	return offset;
}

<* The selection, in the temp allocator. *>
fn String TerminalPanel.get_selected_text(&self)
{
	LineCol[2] selection = self.get_selection();
	DString text;
	text.tinit();
	int first = max(selection[0].line, 0);
	for (int line = first; line <= min(selection[1].line, self.lines.len() - 1); line++)
	{
		if (line > first) text.append_char('\n');
		text.append(self.get_selected_part(line));
	}
	return text.str_view();
}

fn Process? spawn_reader(String[] command, SpawnOptions options = {})
{
	return process::spawn(command, options | INHERIT_ENV, in: process::DISCARD, out: process::CAPTURE, err: process::DISCARD);
}

<* Runs the body for each line that the process prints, until it ends, and frees it. *>
macro void Process.@each_line(&self; @body(String line))
{
	defer (void)self.destroy();
	File output = self.stdout();
	while (true) @pool()
	{
		String? line = io::treadline(&output);
		if (catch line) break;
		@body(line);
	};
	(void)self.join();
}

fn void TerminalPanel.execute(&self, String[] cmd) => @pool()
{
	self.is_open = true;
	self.append_line(string::tformat(">>> Running: %s", string::join(tmem, cmd, " ")));

	Process? process = spawn_reader(cmd, STDERR_TO_STDOUT);
	if (catch process)
	{
		self.append_line("Execution failed.");
		return;
	}
	process.@each_line(; line)
	{
		if (line) self.append_line(line);
	};
}

struct Editor
{
	<* Never empty while the editor runs. *>
	List{Tab} tabs;
	int active_tab_index;
	int pending_close_tab_index;
	int pending_reload_tab_index;
	PendingSaveAction pending_action_after_save;

	Workspace workspace;
	ModalState modal;
	TerminalPanel terminal;
	Autocomplete autocomplete;
	SignaturePopup signature;
	HoverPopup hover;
	SnippetSession snippet;
	LspClient lsp;

	float font_scale;
	KeyModifiers modifiers;
	bool mouse_down;
	<* 2 selects words and 3 selects lines. *>
	int click_count;
	<* What the click selected, which dragging extends. *>
	TextRange click_range;
	bool scrollbar_dragging;
	bool minimap_dragging;
	<* From the top of the dragged thumb to the mouse. *>
	int drag_offset_y;

	float blink_timer;
	bool cursor_visible;
	double last_click_time;
	GfxPoint last_click_pos;
	TextInputWidget* paste_input;
	ModalKind paste_modal;
	double page_hold_start;
	float page_hold_timer;
	String status;
	float status_timer;
	bool should_exit;
}

fn Tab* Editor.active_tab(&self) => &self.tabs[self.active_tab_index];
fn Document* Editor.active_doc(&self) => &self.active_tab().doc;

fn void Editor.init(&self, String root_dir)
{
	*self = {
		.pending_close_tab_index = -1,
		.font_scale = config::settings.font_scale,
		.cursor_visible = true
	};
	self.tabs.init(mem, 8);
	self.workspace.init(root_dir);
	self.modal.init();
	self.terminal.init();
	self.autocomplete.init();
	self.snippet.stops.init(mem);
}

fn void Editor.free(&self)
{
	self.lsp.stop();
	foreach (&tab : self.tabs) tab.doc.free();
	self.tabs.free();
	self.workspace.free();
	self.modal.free();
	self.terminal.free();
	self.autocomplete.free();
	self.snippet.stops.free();
	self.signature.clear();
	self.hover.clear();
	self.status.free(mem);
	*self = {};
}

fn bool Editor.has_tab_or_file(&self, String path)
{
	foreach (&tab : self.tabs)
	{
		if (tab.doc.filepath == path) return true;
	}
	return file::exists(path);
}

<* Opens an empty tab, or one with `text`. *>
fn void Editor.open_untitled(&self, String text = "")
{
	String name = "untitled.c3";
	for (int number = 2; self.has_tab_or_file(name); number++) name = string::tformat("untitled-%d.c3", number);
	Tab tab;
	tab.doc.init(name, content: text.copy(mem));
	self.add_tab(tab);
}

<*
 Opens a file, or goes to its tab. A file that does not exist starts empty.

 @return "False if it cannot be read"
*>
fn bool Editor.open_file(&self, String path)
{
	String absolute_path = get_absolute_path(path);
	foreach (int i, &open_tab : self.tabs)
	{
		if (!open_tab.doc.is_file_specified || get_absolute_path(open_tab.doc.filepath) != absolute_path) continue;
		self.activate_tab(i);
		return true;
	}

	char[] content;
	if (file::exists(path))
	{
		char[]? loaded = file::load(mem, path);
		if (catch err = loaded)
		{
			self.show_status(string::tformat("CANNOT OPEN %s: %s", path, err));
			return false;
		}
		content = loaded;
	}
	Tab tab;
	tab.doc.init(path, file_specified: true, content: content);
	tab.doc.last_disk_mtime = file::last_modified(path) ?? {};
	tab.doc.git.update(path);

	bool replaces_empty_tab = self.tabs.len() == 1 && !self.tabs[0].doc.is_file_specified && !self.tabs[0].doc.is_modified;
	if (replaces_empty_tab) self.remove_tab(0);
	self.add_tab(tab);
	return true;
}

fn void Editor.add_tab(&self, Tab tab)
{
	self.tabs.push(tab);
	self.activate_tab((int)self.tabs.len() - 1);
}

fn void Editor.activate_tab(&self, int index)
{
	self.active_tab_index = index;
	self.reset_cursor_blink();
}

fn void Editor.remove_tab(&self, int index)
{
	Document* doc = &self.tabs[index].doc;
	self.lsp.close_document(doc);
	doc.free();
	self.tabs.remove_at(index);
}

fn void Editor.close_tab(&self, int index)
{
	self.remove_tab(index);
	if (!self.tabs.len())
	{
		self.open_untitled();
		return;
	}
	bool moves_back = index < self.active_tab_index || self.active_tab_index == self.tabs.len();
	self.activate_tab(moves_back ? self.active_tab_index - 1 : self.active_tab_index);
}

<* Closes a tab, after asking what to do with unsaved changes. *>
fn void Editor.request_close_tab(&self, int index)
{
	if (!self.tabs[index].doc.is_modified)
	{
		self.close_tab(index);
		return;
	}
	self.pending_close_tab_index = index;
	self.activate_tab(index);
	self.modal.ask(CONFIRM_CLOSE_TAB, YES);
}

fn String get_tab_title(sz index, Document* doc)
{
	String name = doc.filepath.file_tbasename() ?? doc.filepath;
	return string::tformat("%d: %s%s", index + 1, name, doc.is_modified ? " *" : "");
}

<*
 The width of a tab that starts at `x`, or 0 if it does not fit.

 @param [&in] lm
*>
fn int get_tab_width(String title, int x, LayoutMetrics* lm)
{
	int width = lm.get_text_width(title) + lm.tab_close_width + config::LAYOUT_METRICS.tab_extra_padding;
	width = min(width, lm.screen_w - config::LAYOUT_METRICS.tab_min_w_gap - x);
	return width > lm.tab_close_width + 10 ? width : 0;
}

struct TabHit
{
	int index;
	bool is_close_button;
}

<* The tab title at a mouse position. *>
fn TabHit? Editor.get_tab_at(&self, GfxPoint mouse, LayoutMetrics* lm)
{
	if (mouse.x < 0 || mouse.y < 0 || mouse.y >= lm.tab_bar_height) return NOT_FOUND~;
	int right = 0;
	foreach (int i, &tab : self.tabs)
	{
		int width = get_tab_width(get_tab_title(i, &tab.doc), right, lm);
		if (!width) break;
		right += width;
		if (mouse.x < right) return { i, mouse.x >= right - lm.tab_close_width };
	}
	return NOT_FOUND~;
}

<* The text at the left of the footer. *>
fn String Editor.get_file_label(&self)
{
	Document* doc = self.active_doc();
	String status = self.status_timer > 0 ? string::tformat(" [%s]", self.status) : "";
	return string::tformat("%s%s%s", doc.filepath, doc.is_modified ? " [+]" : "", status);
}

<* Opens the selected file, or lists the selected directory. *>
fn void Editor.open_picked_item(&self, LayoutMetrics* lm)
{
	if (!self.modal.picker.items.len()) return;
	PickerItem* item = &self.modal.picker.items[self.modal.picker.selected_index];
	String path = resolve_path_string(item.target_path);
	if (file::is_dir(path))
	{
		self.modal.input.set_text(item.target_path);
		self.reset_cursor_blink();
		self.modal.update_quick_open_results(&self.workspace);
		return;
	}
	bool goes_to_line = item.line > 0;
	LineCol target = { item.line - 1, max(0, item.col - 1) };
	self.modal.close();
	if (self.open_file(path) && goes_to_line) self.active_tab().goto(target.line, target.col, lm);
}

<* Shows `text` in the footer for a moment. *>
fn void Editor.show_status(&self, String text)
{
	self.status.free(mem);
	self.status = text.copy(mem);
	self.status_timer = config::TIMING.status_duration;
}

<*
 Writes the document to `path`, which becomes its file, or shows why it could not.

 @return "True if the file was written"
*>
fn bool Editor.save_document(&self, Document* doc, String path)
{
	if (catch err = file::save(path, doc.table.get_text()))
	{
		self.show_status(string::tformat("SAVE FAILED: %s", err));
		return false;
	}
	if (path != doc.filepath) self.lsp.close_document(doc);
	String old_path = doc.filepath;
	doc.filepath = path.copy(mem);
	old_path.free(mem);
	doc.is_file_specified = true;
	doc.is_modified = false;
	doc.last_disk_mtime = file::last_modified(doc.filepath) ?? {};
	doc.git.update(doc.filepath);
	self.lsp.did_save(doc);
	self.show_status("SAVED");
	return true;
}

fn void Editor.ask_save_path(&self)
{
	self.modal.kind = SAVE_AS;
	self.modal.input.set_text(self.active_doc().filepath);
}

<* Closes the editor, after asking what to do with unsaved changes. *>
fn void Editor.request_exit(&self)
{
	foreach (&tab : self.tabs)
	{
		if (!tab.doc.is_modified) continue;
		self.modal.ask(CONFIRM_EXIT, YES);
		self.reset_cursor_blink();
		return;
	}
	self.should_exit = true;
}

fn void Editor.reset_cursor_blink(&self)
{
	self.blink_timer = 0;
	self.cursor_visible = true;
}

fn String Editor.get_modal_prompt(&self)
{
	switch (self.modal.kind)
	{
		case GOTO_LINE:           return "GO TO LINE:";
		case FIND:                return string::tformat("FIND (%d matches) %s - [Up/Down] Prev/Next [Esc] Close", self.modal.cached_match_count, self.modal.get_case_label());
		case REPLACE:             return string::tformat("FIND & REPLACE (%d matches) %s - [Enter] Replace [Ctrl+Enter] Replace All [Tab] Switch", self.modal.cached_match_count, self.modal.get_case_label());
		case SAVE_AS:             return "SAVE FILE AS:";
		case QUICK_OPEN:          return string::tformat("QUICK FILE OPEN (Ctrl+O) - %d items", self.modal.picker.items.len());
		case GLOBAL_GREP:         return string::tformat("GLOBAL GREP (Ctrl+Shift+F) - %d matches", self.modal.picker.items.len());
		case SYMBOL_OUTLINE:      return string::tformat("DOCUMENT OUTLINE / SYMBOL PICKER (Ctrl+Shift+R) - %d symbols", self.modal.picker.items.len());
		case CONFIRM_EXIT:        return "UNSAVED CHANGES! Save all files before quitting?";
		case CONFIRM_CLOSE_TAB:   return "UNSAVED CHANGES! Save file before closing tab?";
		case CONFIRM_DISK_RELOAD: return "FILE MODIFIED EXTERNALLY! Reload disk version?";
		case NONE:                return "";
	}
}

<* Where the parts of the open dialog are. Each kind uses some of them. *>
struct ModalLayout
{
	IntRect box;
	IntRect case_toggle;
	IntRect input;
	IntRect second_input;
	IntRect[3] buttons;
	IntRect list;
	int row_height;
	int rows;
}

<* @param [&in] lm *>
fn ModalLayout Editor.get_modal_layout(&self, LayoutMetrics* lm)
{
	const PADDING = config::LAYOUT_METRICS.modal_padding_x;
	const BUTTON_GAP = 12;
	const INPUT_GAP = 10;
	ModalKind kind = self.modal.kind;
	String prompt = self.get_modal_prompt();
	int input_height = max(config::LAYOUT_METRICS.modal_input_box_h_min, lm.char_height + config::LAYOUT_METRICS.modal_input_box_padding);

	int min_width = kind.has_list || kind == REPLACE ? config::LAYOUT_METRICS.modal_wide_min_w : config::LAYOUT_METRICS.modal_min_w;
	int width = min(max(min_width, lm.get_text_width(prompt) + 48), lm.screen_w - config::LAYOUT_METRICS.tab_min_w_gap);
	int height = lm.char_height + input_height + 46;
	if (kind == REPLACE) height += lm.char_height + input_height + 12;
	if (kind.has_list) height = config::LAYOUT_METRICS.modal_list_h;

	ModalLayout layout;
	IntRect box = { (lm.screen_w - width) / 2, (lm.screen_h - height) / 3, width, height };
	layout.box = box;
	int left = box.x + PADDING;
	int inner_width = width - 2 * PADDING;
	int prompt_bottom = box.y + config::LAYOUT_METRICS.modal_padding_y + lm.char_height;

	layout.input = { left, prompt_bottom + (kind == REPLACE ? 6 : 8), inner_width, input_height };
	int input_bottom = layout.input.y + input_height + INPUT_GAP;
	layout.second_input = { left, input_bottom, inner_width, input_height };
	layout.list = { left, input_bottom, inner_width, box.y + height - input_bottom - config::LAYOUT_METRICS.modal_padding_y };
	layout.row_height = max(config::LAYOUT_METRICS.modal_row_h_min, lm.line_height);
	layout.rows = max(1, layout.list.height / layout.row_height);

	int button_width = (inner_width - 2 * BUTTON_GAP) / 3;
	foreach (int i, &button : layout.buttons)
	{
		*button = { left + i * (button_width + BUTTON_GAP), prompt_bottom + 12, button_width, input_height };
	}
	if (kind.is_search)
	{
		String label = self.modal.get_case_label();
		int label_x = left + lm.get_text_width(prompt[:prompt.index_of(label)!!]);
		layout.case_toggle = { label_x - 4, box.y + 12, lm.get_text_width(label) + 8, lm.char_height + 4 };
	}
	return layout;
}

fn HoverTarget Editor.get_hover_target(&self, LayoutMetrics* lm)
{
	GfxPoint mouse = platform::get_mouse_pos();
	if (self.modal.kind.is_search && self.get_modal_layout(lm).case_toggle.contains_point(mouse)) return CASE_TOGGLE;
	if (!self.modal.kind.is_question) return NONE;
	foreach (i, button : self.get_modal_layout(lm).buttons)
	{
		if (button.contains_point(mouse)) return QUESTION_BUTTONS[i];
	}
	return NONE;
}

<* Does what a button of the open question says. *>
fn void Editor.answer(&self, HoverTarget button)
{
	if (button == NONE) return;
	if (button == CANCEL)
	{
		self.cancel_modal();
		return;
	}
	bool is_yes = button == YES;
	ModalKind question = self.modal.kind;
	self.modal.close();
	switch (question)
	{
		case CONFIRM_CLOSE_TAB:
			int index = self.pending_close_tab_index;
			Document* doc = &self.tabs[index].doc;
			if (is_yes && !doc.is_file_specified)
			{
				self.ask_save_path();
				return;
			}
			self.pending_close_tab_index = -1;
			if (!is_yes || self.save_document(doc, doc.filepath)) self.close_tab(index);
		case CONFIRM_EXIT:
			foreach (int i, &tab : self.tabs)
			{
				if (!is_yes || !tab.doc.is_modified || self.save_document(&tab.doc, tab.doc.filepath)) continue;
				self.activate_tab(i);
				return;
			}
			self.should_exit = true;
		case CONFIRM_DISK_RELOAD:
			if (!is_yes) return;
			if (catch err = self.tabs[self.pending_reload_tab_index].reload())
			{
				self.show_status(string::tformat("RELOAD FAILED: %s", err));
				return;
			}
			self.show_status("RELOADED");
		default:
			unreachable("Not a question");
	}
}

<* Closes the dialog and forgets what was to happen after it. *>
fn void Editor.cancel_modal(&self)
{
	self.pending_close_tab_index = -1;
	self.pending_action_after_save = NONE;
	self.modal.close();
}

<* Saves the document of the "save as" dialog, then does what waited for it. *>
fn void Editor.finish_save_as(&self)
{
	String path = resolve_path_string(self.modal.input.view());
	int closing_index = self.pending_close_tab_index;
	PendingSaveAction action = self.pending_action_after_save;
	if (path)
	{
		if (!self.save_document(self.active_doc(), path)) return;
		self.workspace.invalidate_files();
	}
	self.cancel_modal();
	if (!path) return;
	if (closing_index >= 0) self.close_tab(closing_index);
	if (action != NONE) self.run_file(action);
}

fn void Editor.run_file(&self, PendingSaveAction action)
{
	Document* doc = self.active_doc();
	if (!doc.is_file_specified)
	{
		self.ask_save_path();
		self.pending_action_after_save = action;
		return;
	}
	if (doc.is_modified && !self.save_document(doc, doc.filepath)) return;
	self.terminal.execute({ "c3c", action == RUN_FILE ? "compile-run" : "compile", doc.filepath });
}

<* Runs or builds the project or, without one, the active file. *>
fn void Editor.run_project(&self, PendingSaveAction action)
{
	if (file::exists("project.json"))
	{
		self.terminal.execute({ "c3c", action == RUN_FILE ? "run" : "build" });
		return;
	}
	if (self.active_doc().is_file_specified) self.run_file(action);
}

fn String? get_session_file_path(String workspace_dir) @local
{
	Path dir = path::config_directory(tmem)!.tappend("c3ed")!;
	(void)path::mkdir(dir, recursive: true);
	return dir.tappend(string::tformat("session_%x.ini", workspace_dir.hash()))!;
}

fn void Editor.save_session(&self, String workspace_dir) => @pool()
{
	String? session_path = get_session_file_path(workspace_dir);
	if (catch session_path) return;

	Object* root = object::new_obj(tmem);
	Object* session = object::new_obj(tmem);
	session.set("active_tab", string::tformat("%d", self.active_tab_index));
	session.set("font_scale", string::tformat("%f", self.font_scale));
	session.set("terminal_open", string::tformat("%s", self.terminal.is_open));
	session.set("tab_count", string::tformat("%d", self.tabs.len()));
	root.set("session", session);

	foreach (i, &tab : self.tabs)
	{
		Cursor* cursor = tab.doc.primary_cursor();
		Object* section = object::new_obj(tmem);
		section.set("filepath", tab.doc.filepath);
		section.set("is_file_specified", string::tformat("%s", tab.doc.is_file_specified));
		section.set("scroll_line", string::tformat("%d", tab.scroll_line));
		section.set("scroll_col", string::tformat("%d", tab.scroll_col));
		section.set("cursor_pos", string::tformat("%d", cursor.pos));
		section.set("cursor_anchor", string::tformat("%d", cursor.anchor));
		root.set(string::tformat("tab_%d", i), section);
	}
	(void)file::save(session_path, ini::encode(tmem, root));
}

<* Opens the tabs of the last session in `workspace_dir`, if there was one. *>
fn void? Editor.load_session(&self, String workspace_dir) => @pool()
{
	String content = (String)file::load(tmem, get_session_file_path(workspace_dir)!)!;
	Object* root = ini::parse(tmem, content)!;
	Object* session = root.get("session")!;

	int tab_count = session.get_int("tab_count") ?? 0;
	for (int i = 0; i < tab_count; i++)
	{
		Object* section = root.get(string::tformat("tab_%d", i))!;
		if (get_ini_bool(section, "is_file_specified"))
		{
			if (!self.open_file(section.get_string("filepath")!)) continue;
		}
		else
		{
			self.open_untitled();
		}
		Tab* tab = self.active_tab();
		tab.scroll_line = math::clamp(section.get_int("scroll_line") ?? 0, 0, tab.doc.get_total_lines() - 1);
		tab.scroll_col = section.get_int("scroll_col") ?? 0;
		tab.doc.select(
			min(section.get_int("cursor_anchor") ?? 0, tab.doc.table.len()),
			min(section.get_int("cursor_pos") ?? 0, tab.doc.table.len())
		);
	}
	self.active_tab_index = math::clamp(session.get_int("active_tab") ?? 0, 0, max(0, (int)self.tabs.len() - 1));
	self.set_font_scale(session.get_string("font_scale").to_float() ?? self.font_scale);
	self.terminal.is_open = get_ini_bool(session, "terminal_open");
	self.reset_cursor_blink();
}

fn bool get_ini_bool(Object* section, String key) @local => (section.get_string(key) ?? "") == "true";

<* Moves every cursor. Unless `selects`, the selections end. *>
macro void Document.@move_cursors(&self, bool selects, bool keeps_columns = false; @body(Cursor* cur))
{
	foreach (&cur : self.cursors)
	{
		@body(cur);
		if (!selects) cur.anchor = cur.pos;
	}
	self.normalize_cursors(keeps_columns);
}

<* Asks for the clipboard text. It goes to `input` or the active tab, even if the focus moves before it arrives. *>
fn void Editor.request_paste(&self, TextInputWidget* input = null)
{
	foreach (&tab : self.tabs) tab.is_paste_target = false;
	if (!input) self.active_tab().is_paste_target = true;
	self.paste_input = input;
	self.paste_modal = self.modal.kind;
	platform::request_paste();
}

fn void Editor.paste_into_tab(&self, String text, LayoutMetrics* lm)
{
	foreach (&tab : self.tabs)
	{
		if (!tab.is_paste_target) continue;
		tab.is_paste_target = false;
		tab.doc.insert_text(text);
		tab.ensure_cursor_visible(lm);
	}
}

<* Everything on screen that moving the mouse can change. *>
fn sz[9] Editor.mouse_state(&self)
{
	Tab* tab = self.active_tab();
	Cursor* cursor = tab.doc.primary_cursor();
	return {
		cursor.pos,
		cursor.anchor,
		tab.scroll_line,
		self.terminal.sel_end.line,
		self.terminal.sel_end.col,
		(sz)self.terminal.has_selection(),
		self.modal.hover.ordinal,
		(sz)self.cursor_visible,
		self.hover.info.text.len
	};
}

<* Seconds until something changes on its own: the caret, a message, a search or a file check. *>
fn float Editor.time_to_next_update(&self)
{
	float seconds = config::TIMING.cursor_blink_interval - self.blink_timer;
	if (self.status_timer > 0) seconds = min(seconds, self.status_timer);
	if (self.modal.kind == GLOBAL_GREP && self.modal.grep_dirty)
	{
		seconds = min(seconds, (float)(self.modal.grep_due_time - platform::get_time()));
	}
	if (self.hover.due_time) seconds = min(seconds, (float)(self.hover.due_time - platform::get_time()));
	if (config::settings.file_watcher_enabled)
	{
		seconds = min(seconds, config::TIMING.file_watcher_interval - self.workspace.watch_timer);
	}
	return seconds;
}

fn void Editor.set_font_scale(&self, float scale)
{
	self.font_scale = math::clamp(scale, config::LAYOUT_METRICS.min_font_scale, config::LAYOUT_METRICS.max_font_scale);
}

<* Opens a dialog with an empty input. *>
fn void Editor.open_modal(&self, ModalKind kind)
{
	self.modal.kind = kind;
	self.modal.input.set_text("");
}

fn void Editor.open_find(&self, ModalKind kind)
{
	Document* doc = self.active_doc();
	Cursor* cur = doc.primary_cursor();
	self.modal.kind = kind;
	if (cur.has_selection() && doc.get_line(cur.pos) == doc.get_line(cur.anchor))
	{
		self.modal.input.set_text(doc.table.get_slice(cur.sel_start(), cur.sel_end()));
	}
	self.modal.focus_field = 0;
	self.modal.update_cached_search_matches(doc);
}

<* Does what a key is bound to, then scrolls to the cursor if the command moved it. *>
fn void Editor.dispatch_command(&self, EditorCommand cmd, LayoutMetrics* lm)
{
	Tab* tab = self.active_tab();
	Document* doc = &tab.doc;
	int tab_count = (int)self.tabs.len();
	bool shift = self.modifiers.shift;

	switch (cmd)
	{
		case NONE:
			return;

		case NEW_TAB:
			self.open_untitled();
		case CLOSE_TAB:
			self.request_close_tab(self.active_tab_index);
		case NEXT_TAB:
			self.activate_tab((self.active_tab_index + 1) % tab_count);
		case PREV_TAB:
			self.activate_tab((self.active_tab_index + tab_count - 1) % tab_count);
		case TAB_1:
		case TAB_2:
		case TAB_3:
		case TAB_4:
		case TAB_5:
		case TAB_6:
		case TAB_7:
		case TAB_8:
		case TAB_9:
			int index = cmd.ordinal - EditorCommand.TAB_1.ordinal;
			if (index < tab_count) self.activate_tab(index);

		case MOVE_LEFT:
			doc.@move_cursors(shift; cur)
			{
				cur.pos = !shift && cur.has_selection() ? cur.sel_start() : get_prev_char_pos(&doc.table, cur.pos);
			};
		case MOVE_RIGHT:
			doc.@move_cursors(shift; cur)
			{
				cur.pos = !shift && cur.has_selection() ? cur.sel_end() : get_next_char_pos(&doc.table, cur.pos);
			};
		case MOVE_WORD_LEFT:
			doc.@move_cursors(shift; cur) { cur.pos = get_prev_word_pos(&doc.table, cur.pos); };
		case MOVE_WORD_RIGHT:
			doc.@move_cursors(shift; cur) { cur.pos = get_next_word_pos(&doc.table, cur.pos); };
		case MOVE_UP:
			doc.@move_cursors(shift, keeps_columns: true; cur)
			{
				int line = doc.get_line(cur.pos);
				cur.pos = line > 0 ? doc.get_pos_from_line_col(line - 1, cur.target_col) : 0;
			};
		case MOVE_DOWN:
			doc.@move_cursors(shift, keeps_columns: true; cur)
			{
				cur.pos = doc.get_pos_from_line_col(doc.get_line(cur.pos) + 1, cur.target_col);
			};
		case PAGE_UP:
		case PAGE_DOWN:
			int pages = 1 + min((int)(self.page_hold_timer * config::TIMING.page_hold_multiplier), config::TIMING.max_page_speed);
			int step = lm.visible_lines * (cmd == PAGE_UP ? -pages : pages);
			doc.@move_cursors(shift, keeps_columns: true; cur)
			{
				int line = math::clamp(doc.get_line(cur.pos) + step, 0, doc.get_total_lines() - 1);
				cur.pos = doc.get_pos_from_line_col(line, cur.target_col);
			};
		case MOVE_LINE_START:
			doc.@move_cursors(shift; cur) { cur.pos = doc.get_line_start(cur.pos); };
		case MOVE_LINE_END:
			doc.@move_cursors(shift; cur) { cur.pos = doc.get_line_end(cur.pos); };
		case MOVE_FILE_START:
			doc.set_cursor(0);
		case MOVE_FILE_END:
			doc.set_cursor(doc.table.len());
		case JUMP_MATCHING_BRACKET:
			doc.jump_to_matching_bracket(shift);

		case SELECT_ALL:
			doc.drop_other_cursors();
			doc.select(0, doc.table.len());
		case SELECT_TO_TOP:
			doc.@move_cursors(selects: true; cur) { cur.pos = 0; };
		case SELECT_TO_BOTTOM:
			doc.@move_cursors(selects: true; cur) { cur.pos = doc.table.len(); };
		case CLEAR_SELECTION:
			if (doc.cursors.len() == 1) doc.primary_cursor().move_to(doc.primary_cursor().pos);
			doc.drop_other_cursors();
		case ADD_CURSOR_ABOVE:
			doc.add_cursor_vertical(above: true);
		case ADD_CURSOR_BELOW:
			doc.add_cursor_vertical(above: false);
		case ADD_NEXT_OCCURRENCE:
			tab.add_next_occurrence(lm);
			self.reset_cursor_blink();
			return;

		case BACKSPACE:
			doc.delete_to(&get_prev_char_pos);
		case DELETE:
			doc.delete_to(&get_next_char_pos);
		case DELETE_WORD_LEFT:
			doc.delete_to(&get_prev_word_pos);
		case DELETE_WORD_RIGHT:
			doc.delete_to(&get_next_word_pos);
		case ENTER:
			doc.handle_enter();
		case INSERT_TAB:
			doc.has_selection() ? doc.indent_block() : doc.insert_text("\t");
		case OUTDENT:
			doc.outdent_block();
		case DUPLICATE_LINE:
			doc.duplicate_line();
		case DELETE_LINE:
			doc.delete_line();
		case MOVE_LINE_UP:
			doc.move_lines_vertical(move_up: true);
		case MOVE_LINE_DOWN:
			doc.move_lines_vertical(move_up: false);
		case TOGGLE_COMMENT:
			doc.toggle_comment();
		case TO_UPPERCASE:
			doc.convert_case_selection(to_upper: true);
		case TO_LOWERCASE:
			doc.convert_case_selection(to_upper: false);
		case CUT:
			doc.copy_selection();
			doc.insert_text("");
		case UNDO:
			doc.step_history(is_undo: true);
		case REDO:
			doc.step_history(is_undo: false);

		case COPY:
			doc.copy_selection();
			return;
		case PASTE:
			self.request_paste();
			return;

		case OPEN_FIND:
			self.open_find(FIND);
			return;
		case OPEN_REPLACE:
			self.open_find(REPLACE);
			return;
		case FIND_NEXT:
			self.modal.find_next(tab, lm);
			return;
		case FIND_PREV:
			self.modal.find_next(tab, lm, reverse: true);
			return;
		case OPEN_QUICK_OPEN:
			self.open_modal(QUICK_OPEN);
			self.workspace.refresh_files();
			self.modal.update_quick_open_results(&self.workspace);
			return;
		case OPEN_GLOBAL_GREP:
			self.open_modal(GLOBAL_GREP);
			self.workspace.refresh_files();
			self.modal.clear_picker();
			return;
		case OPEN_GOTO_LINE:
			self.open_modal(GOTO_LINE);
			return;
		case OPEN_SYMBOL_OUTLINE:
			self.open_modal(SYMBOL_OUTLINE);
			self.modal.clear_outline();
			self.modal.clear_picker();
			self.lsp.request_symbols(OUTLINE, doc);
			return;

		case TRIGGER_AUTOCOMPLETE:
			self.suggest(is_forced: true);
			return;
		case GOTO_DEFINITION:
			self.goto_definition();
			return;
		case GOTO_NEXT_SYMBOL:
			self.lsp.request_symbols(NEXT_SYMBOL, doc);
			return;
		case FORMAT:
			self.format();
			return;

		case BUILD_PROJECT:
			self.run_project(COMPILE_FILE);
			return;
		case RUN_PROJECT:
			self.run_project(RUN_FILE);
			return;
		case COMPILE_THIS_FILE:
			self.run_file(COMPILE_FILE);
			return;
		case RUN_THIS_FILE:
			self.run_file(RUN_FILE);
			return;
		case TOGGLE_TERMINAL:
			self.terminal.is_open = !self.terminal.is_open;
			return;

		case SAVE_FILE:
			doc.is_file_specified ? (void)self.save_document(doc, doc.filepath) : self.ask_save_path();
			return;
		case SAVE_AS:
			self.ask_save_path();
			return;
		case QUIT:
			self.request_exit();
			return;
		case ZOOM_IN:
			self.set_font_scale(self.font_scale + config::LAYOUT_METRICS.font_zoom_step);
			return;
		case ZOOM_OUT:
			self.set_font_scale(self.font_scale - config::LAYOUT_METRICS.font_zoom_step);
			return;
	}
	self.active_tab().ensure_cursor_visible(lm);
}
