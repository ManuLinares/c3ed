module c3ed;
import std;

enum C3cAction : char
{
	NONE,
	RUN,
	BUILD
}

struct Editor
{
	<* Never empty while the editor runs. *>
	List{Tab} tabs;
	int active_tab_index;
	int pending_close_tab_index;
	int pending_reload_tab_index;
	C3cAction pending_action_after_save;

	Workspace workspace;
	ModalState modal;
	TerminalPanel terminal;
	Autocomplete autocomplete;
	SignaturePopup signature;
	HoverPopup hover;
	SnippetSession snippet;
	PlaceHistory history;
	PanelList references;
	BackupStore backups;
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
	bool panel_scrollbar_dragging;
	bool panel_resizing;
	<* From the top of the dragged thumb or panel to the mouse. *>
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
	self.history.places.init(mem);
	self.references.init();
}

fn void Editor.free(&self)
{
	stop_client(&self.lsp);
	foreach (&tab : self.tabs) tab.doc.free();
	self.tabs.free();
	self.workspace.free();
	self.modal.free();
	self.terminal.free();
	self.autocomplete.free();
	self.snippet.stops.free();
	self.history.free();
	self.references.free();
	self.backups.free();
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
fn bool open_file(Editor* editor, String path)
{
	String absolute_path = get_absolute_path(path);
	foreach (int idx, &open_tab : editor.tabs)
	{
		if (!open_tab.doc.is_file_specified || get_absolute_path(open_tab.doc.filepath) != absolute_path) continue;
		editor.activate_tab(idx);
		return true;
	}

	char[] content;
	if (file::exists(path))
	{
		char[]? loaded = file::load(mem, path);
		if (catch err = loaded)
		{
			editor.show_status(string::tformat("CANNOT OPEN %s: %s", path, err));
			return false;
		}
		content = loaded;
	}
	Tab tab;
	tab.doc.init(path, file_specified: true, content: content);
	tab.doc.last_disk_mtime = file::last_modified(path) ?? {};
	update_git_marks(&tab.doc.git, path);

	bool replaces_empty_tab = editor.tabs.len() == 1 && !editor.tabs[0].doc.is_file_specified && !editor.tabs[0].doc.is_modified;
	if (replaces_empty_tab) remove_tab(editor, 0);
	editor.add_tab(tab);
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

fn void remove_tab(Editor* editor, int index)
{
	Document* doc = &editor.tabs[index].doc;
	send_did_close(&editor.lsp, doc);
	doc.discard_backup();
	doc.free();
	editor.tabs.remove_at(index);
}

fn void close_tab(Editor* editor, int index)
{
	remove_tab(editor, index);
	if (!editor.tabs.len())
	{
		editor.open_untitled();
		return;
	}
	bool moves_back = index < editor.active_tab_index || editor.active_tab_index == editor.tabs.len();
	editor.activate_tab(moves_back ? editor.active_tab_index - 1 : editor.active_tab_index);
}

<* Closes a tab, after asking what to do with unsaved changes. *>
fn void request_close_tab(Editor* editor, int index)
{
	if (!editor.tabs[index].doc.is_modified)
	{
		close_tab(editor, index);
		return;
	}
	editor.pending_close_tab_index = index;
	editor.activate_tab(index);
	editor.modal.ask(CONFIRM_CLOSE_TAB, YES);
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

fn TabHit? Editor.get_tab_at(&self, GfxPoint mouse, LayoutMetrics* lm)
{
	if (mouse.x < 0 || mouse.y < 0 || mouse.y >= lm.tab_bar_height) return NOT_FOUND~;
	int right = 0;
	foreach (int idx, &tab : self.tabs)
	{
		int width = get_tab_width(get_tab_title(idx, &tab.doc), right, lm);
		if (!width) break;
		right += width;
		if (mouse.x < right) return { idx, mouse.x >= right - lm.tab_close_width };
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

<* Opens the selected file, lists the selected directory or runs the selected command. *>
fn void open_picked_item(Editor* editor, LayoutMetrics* lm)
{
	if (!editor.modal.picker.items.len()) return;
	PickerItem* item = &editor.modal.picker.items[editor.modal.picker.selected_index];
	if (editor.modal.kind == SHORTCUTS)
	{
		editor.modal.close();
		dispatch_command(editor, item.command, lm);
		return;
	}
	String path = resolve_path_string(item.target_path);
	if (file::is_dir(path))
	{
		editor.modal.input.set_text(item.target_path);
		editor.reset_cursor_blink();
		update_quick_open_results(&editor.modal, &editor.workspace);
		return;
	}
	bool goes_to_line = item.line > 0;
	LineCol target = { item.line - 1, max(0, item.col - 1) };
	editor.modal.close();
	if (!open_file(editor, path) || !goes_to_line) return;
	editor.active_tab().goto(target.line, target.col, lm);
	editor.history.has_jumped = true;
}

<* Shows `text` in the footer for a moment. *>
fn void Editor.show_status(&self, String text)
{
	self.status.free(mem);
	self.status = text.copy(mem);
	self.status_timer = config::TIMING.status_duration;
}

<*
 Writes the document to `path`, which becomes its file.

 @param [&inout] doc
*>
fn void? write_document(Document* doc, String path)
{
	write_file(path, doc.table.get_text())!;
	String old_path = doc.filepath;
	doc.filepath = path.copy(mem);
	old_path.free(mem);
	doc.is_file_specified = true;
	doc.is_modified = false;
	doc.last_edit = OTHER;
	doc.last_disk_mtime = file::last_modified(doc.filepath) ?? {};
	update_git_marks(&doc.git, doc.filepath);
}

<*
 Writes the document to `path`, which becomes its file, or shows why it could not.

 @param [&inout] doc
 @return "True if the file was written"
*>
fn bool save_document(Editor* editor, Document* doc, String path)
{
	bool is_renamed = path != doc.filepath;
	if (catch err = write_document(doc, path))
	{
		editor.show_status(string::tformat("SAVE FAILED: %s", err));
		return false;
	}
	if (is_renamed) send_did_close(&editor.lsp, doc);
	send_did_save(&editor.lsp, doc);
	editor.show_status("SAVED");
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
		case RENAME:              return string::tformat("RENAME %s TO:", self.modal.old_name);
		case QUICK_OPEN:          return string::tformat("QUICK FILE OPEN (Ctrl+O) - %d items", self.modal.picker.items.len());
		case GLOBAL_GREP:         return string::tformat("GLOBAL GREP (Ctrl+Shift+F) - %d matches", self.modal.picker.items.len());
		case SYMBOL_OUTLINE:      return string::tformat("DOCUMENT OUTLINE / SYMBOL PICKER (Ctrl+Shift+R) - %d symbols", self.modal.picker.items.len());
		case SHORTCUTS:           return string::tformat("SHORTCUTS (F1) - %d commands - [Enter] Run", self.modal.picker.items.len());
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
	foreach (int idx, &button : layout.buttons)
	{
		*button = { left + idx * (button_width + BUTTON_GAP), prompt_bottom + 12, button_width, input_height };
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
	if (self.modal.kind == NONE && lm.get_panel_button().contains_point(mouse)) return PANEL_BUTTON;
	if (self.modal.kind.is_search && self.get_modal_layout(lm).case_toggle.contains_point(mouse)) return CASE_TOGGLE;
	if (!self.modal.kind.is_question) return NONE;
	foreach (idx, button : self.get_modal_layout(lm).buttons)
	{
		if (button.contains_point(mouse)) return QUESTION_BUTTONS[idx];
	}
	return NONE;
}

<* Does what a button of the open question says. *>
fn void answer_question(Editor* editor, HoverTarget button)
{
	if (button == NONE) return;
	if (button == CANCEL)
	{
		editor.cancel_modal();
		return;
	}
	bool is_yes = button == YES;
	ModalKind question = editor.modal.kind;
	editor.modal.close();
	switch (question)
	{
		case CONFIRM_CLOSE_TAB:
			int index = editor.pending_close_tab_index;
			Document* doc = &editor.tabs[index].doc;
			if (is_yes && !doc.is_file_specified)
			{
				editor.ask_save_path();
				return;
			}
			editor.pending_close_tab_index = -1;
			if (!is_yes || save_document(editor, doc, doc.filepath)) close_tab(editor, index);
		case CONFIRM_EXIT:
			foreach (int idx, &tab : editor.tabs)
			{
				if (!is_yes || !tab.doc.is_modified || save_document(editor, &tab.doc, tab.doc.filepath)) continue;
				editor.activate_tab(idx);
				return;
			}
			editor.should_exit = true;
		case CONFIRM_DISK_RELOAD:
			if (!is_yes) return;
			if (catch err = reload_tab(&editor.tabs[editor.pending_reload_tab_index]))
			{
				editor.show_status(string::tformat("RELOAD FAILED: %s", err));
				return;
			}
			editor.show_status("RELOADED");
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

<*
 Saves the document of the "save as" dialog, then does what waited for it.

 @param [&inout] editor
*>
fn void finish_save_as(Editor* editor)
{
	String path = resolve_path_string(editor.modal.input.view());
	int closing_index = editor.pending_close_tab_index;
	C3cAction action = editor.pending_action_after_save;
	if (path)
	{
		if (!save_document(editor, editor.active_doc(), path)) return;
		editor.workspace.invalidate_files();
	}
	editor.cancel_modal();
	if (!path) return;
	if (closing_index >= 0) close_tab(editor, closing_index);
	if (action != NONE) run_file(editor, action);
}

fn void run_file(Editor* editor, C3cAction action)
{
	Document* doc = editor.active_doc();
	if (!doc.is_file_specified)
	{
		editor.ask_save_path();
		editor.pending_action_after_save = action;
		return;
	}
	if (doc.is_modified && !save_document(editor, doc, doc.filepath)) return;
	run_in_terminal(&editor.terminal, { "c3c", action == RUN ? "compile-run" : "compile", doc.filepath });
}

<* Runs or builds the project or, without one, the active file. *>
fn void run_project(Editor* editor, C3cAction action)
{
	if (file::exists("project.json"))
	{
		foreach (&tab : editor.tabs)
		{
			Document* doc = &tab.doc;
			if (doc.is_modified && doc.is_file_specified && !save_document(editor, doc, doc.filepath)) return;
		}
		run_in_terminal(&editor.terminal, { "c3c", action == RUN ? "run" : "build" });
		return;
	}
	if (editor.active_doc().is_file_specified) run_file(editor, action);
}

<* The path that holds the `kind` of data of a folder. *>
fn String? get_data_path(String workspace_dir, String kind)
{
	Path dir = path::config_directory(tmem)!.tappend("c3ed")!;
	(void)path::mkdir(dir, recursive: true);
	return dir.tappend(string::tformat("%s_%x", kind, workspace_dir.hash()))!;
}

fn String? get_session_file_path(String workspace_dir) @local
{
	return string::tformat("%s.ini", get_data_path(workspace_dir, "session"));
}

fn void save_session(Editor* editor, String workspace_dir) => @pool()
{
	String? session_path = get_session_file_path(workspace_dir);
	if (catch session_path) return;

	Object* root = object::new_obj(tmem);
	Object* session = object::new_obj(tmem);
	session.set("active_tab", string::tformat("%d", editor.active_tab_index));
	session.set("font_scale", string::tformat("%f", editor.font_scale));
	session.set("terminal_open", string::tformat("%s", editor.terminal.is_open));
	session.set("panel_height", string::tformat("%d", editor.terminal.height));
	session.set("tab_count", string::tformat("%d", editor.tabs.len()));
	root.set("session", session);

	foreach (idx, &tab : editor.tabs)
	{
		Cursor* cursor = tab.doc.primary_cursor();
		Object* section = object::new_obj(tmem);
		section.set("filepath", tab.doc.filepath);
		section.set("is_file_specified", string::tformat("%s", tab.doc.is_file_specified));
		section.set("scroll_line", string::tformat("%d", tab.scroll_line));
		section.set("scroll_col", string::tformat("%d", tab.scroll_col));
		section.set("cursor_pos", string::tformat("%d", cursor.pos));
		section.set("cursor_anchor", string::tformat("%d", cursor.anchor));
		root.set(string::tformat("tab_%d", idx), section);
	}
	(void)file::save(session_path, ini::encode(tmem, root));
}

<* Opens the tabs of the last session in `workspace_dir`, if there was one. *>
fn void? load_session(Editor* editor, String workspace_dir) => @pool()
{
	String content = (String)file::load(tmem, get_session_file_path(workspace_dir)!)!;
	Object* root = ini::parse(tmem, content)!;
	Object* session = root.get("session")!;

	int tab_count = session.get_int("tab_count") ?? 0;
	for (int idx = 0; idx < tab_count; idx++)
	{
		Object* section = root.get(string::tformat("tab_%d", idx))!;
		if (get_ini_bool(section, "is_file_specified"))
		{
			if (!open_file(editor, section.get_string("filepath")!)) continue;
		}
		else
		{
			editor.open_untitled();
		}
		Tab* tab = editor.active_tab();
		tab.scroll_line = math::clamp(section.get_int("scroll_line") ?? 0, 0, tab.doc.get_total_lines() - 1);
		tab.scroll_col = section.get_int("scroll_col") ?? 0;
		tab.doc.select(
			min(section.get_int("cursor_anchor") ?? 0, tab.doc.table.len()),
			min(section.get_int("cursor_pos") ?? 0, tab.doc.table.len())
		);
	}
	editor.active_tab_index = math::clamp(session.get_int("active_tab") ?? 0, 0, max(0, (int)editor.tabs.len() - 1));
	editor.set_font_scale(session.get_string("font_scale").to_float() ?? editor.font_scale);
	editor.terminal.is_open = get_ini_bool(session, "terminal_open");
	editor.terminal.height = session.get_int("panel_height") ?? editor.terminal.height;
	editor.reset_cursor_blink();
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

<*
 Asks for the clipboard text. It goes to `input` or the active tab, even if the focus moves before it arrives.

 @param [&inout] editor
*>
fn void request_paste(Editor* editor, TextInputWidget* input = null)
{
	foreach (&tab : editor.tabs) tab.is_paste_target = false;
	if (!input) editor.active_tab().is_paste_target = true;
	editor.paste_input = input;
	editor.paste_modal = editor.modal.kind;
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

<* Seconds until something changes on its own: the caret, a message, a search or a file check. *>
fn float Editor.time_to_next_update(&self)
{
	float seconds = config::TIMING.cursor_blink_interval - self.blink_timer;
	if (self.status_timer > 0) seconds = min(seconds, self.status_timer);
	if (self.modal.kind == GLOBAL_GREP && self.modal.grep_dirty)
	{
		seconds = min(seconds, (float)(self.modal.grep_due_time - platform::get_time()));
	}
	foreach (&tab : self.tabs)
	{
		if (tab.doc.backup_due) seconds = min(seconds, (float)(tab.doc.backup_due - platform::get_time()));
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

<*
 Does what a key is bound to, then scrolls to the cursor if the command moved it.

 @param [&inout] editor
*>
fn void dispatch_command(Editor* editor, EditorCommand cmd, LayoutMetrics* lm)
{
	Tab* tab = editor.active_tab();
	Document* doc = &tab.doc;
	int tab_count = (int)editor.tabs.len();
	bool shift = editor.modifiers.shift;

	switch (cmd)
	{
		case NONE:
			return;

		case NEW_TAB:
			editor.open_untitled();
		case CLOSE_TAB:
			request_close_tab(editor, editor.active_tab_index);
		case NEXT_TAB:
			editor.activate_tab((editor.active_tab_index + 1) % tab_count);
		case PREV_TAB:
			editor.activate_tab((editor.active_tab_index + tab_count - 1) % tab_count);
		case TAB_1..TAB_9:
			int index = cmd.ordinal - EditorCommand.TAB_1.ordinal;
			if (index < tab_count) editor.activate_tab(index);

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
			int pages = 1 + min((int)(editor.page_hold_timer * config::TIMING.page_hold_multiplier), config::TIMING.max_page_speed);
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
			if (shift && doc.has_selection()) nextcase MOVE_UP;
			doc.add_cursor_vertical(above: true);
		case ADD_CURSOR_BELOW:
			if (shift && doc.has_selection()) nextcase MOVE_DOWN;
			doc.add_cursor_vertical(above: false);
		case ADD_NEXT_OCCURRENCE:
			tab.add_next_occurrence(lm);
			editor.reset_cursor_blink();
			return;

		case BACKSPACE:
			doc.delete_to(&get_prev_char_pos, DELETE_LEFT);
		case DELETE:
			doc.delete_to(&get_next_char_pos, DELETE_RIGHT);
		case DELETE_WORD_LEFT:
			doc.delete_to(&get_prev_word_pos);
		case DELETE_WORD_RIGHT:
			doc.delete_to(&get_next_word_pos);
		case ENTER:
			doc.handle_enter();
		case INSERT_TAB:
			if (doc.has_selection())
			{
				doc.indent_block();
			}
			else
			{
				doc.insert_text("\t");
			}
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
			copy_selection(doc);
			doc.insert_text("");
		case UNDO:
			doc.step_history(is_undo: true);
		case REDO:
			doc.step_history(is_undo: false);

		case COPY:
			copy_selection(doc);
			return;
		case PASTE:
			request_paste(editor);
			return;

		case OPEN_FIND:
			editor.open_find(FIND);
			return;
		case OPEN_REPLACE:
			editor.open_find(REPLACE);
			return;
		case FIND_NEXT:
			find_next(&editor.modal, tab, lm);
			return;
		case FIND_PREV:
			find_next(&editor.modal, tab, lm, reverse: true);
			return;
		case OPEN_QUICK_OPEN:
			editor.open_modal(QUICK_OPEN);
			refresh_files(&editor.workspace);
			update_quick_open_results(&editor.modal, &editor.workspace);
			return;
		case OPEN_GLOBAL_GREP:
			editor.open_modal(GLOBAL_GREP);
			refresh_files(&editor.workspace);
			editor.modal.clear_picker();
			return;
		case OPEN_GOTO_LINE:
			editor.open_modal(GOTO_LINE);
			return;
		case OPEN_SYMBOL_OUTLINE:
			editor.open_modal(SYMBOL_OUTLINE);
			editor.modal.clear_outline();
			editor.modal.clear_picker();
			request_symbols(&editor.lsp, OUTLINE, doc);
			return;

		case SHOW_SHORTCUTS:
			editor.open_modal(SHORTCUTS);
			editor.modal.update_shortcut_results();
			return;

		case TRIGGER_AUTOCOMPLETE:
			suggest(editor, is_forced: true);
			return;
		case GOTO_DEFINITION:
			goto_definition(editor);
			return;
		case FIND_REFERENCES:
			find_references(editor);
			return;
		case NEXT_REFERENCE:
			step_item(editor, &editor.references, 1, lm);
			return;
		case PREV_REFERENCE:
			step_item(editor, &editor.references, -1, lm);
			return;
		case RENAME:
			editor.ask_new_name();
			return;
		case GO_BACK:
			go_to_place(editor, -1, lm);
			return;
		case GO_FORWARD:
			go_to_place(editor, 1, lm);
			return;
		case GOTO_NEXT_SYMBOL:
			request_symbols(&editor.lsp, NEXT_SYMBOL, doc);
			return;
		case FORMAT:
			format_active_doc(editor);
			return;

		case BUILD_PROJECT:
			run_project(editor, BUILD);
			return;
		case RUN_PROJECT:
			run_project(editor, RUN);
			return;
		case COMPILE_THIS_FILE:
			run_file(editor, BUILD);
			return;
		case RUN_THIS_FILE:
			run_file(editor, RUN);
			return;
		case TOGGLE_TERMINAL:
			toggle_panel(&editor.terminal, OUTPUT);
			return;
		case TOGGLE_PROBLEMS:
			toggle_panel(&editor.terminal, PROBLEMS);
			if (editor.terminal.is_open) request_problems(editor);
			return;
		case NEXT_PROBLEM:
			step_item(editor, &editor.workspace.diagnostics, 1, lm);
			return;
		case PREV_PROBLEM:
			step_item(editor, &editor.workspace.diagnostics, -1, lm);
			return;

		case SAVE_FILE:
			if (!doc.is_file_specified) nextcase SAVE_AS;
			save_document(editor, doc, doc.filepath);
			return;
		case SAVE_AS:
			editor.ask_save_path();
			return;
		case QUIT:
			editor.request_exit();
			return;
		case ZOOM_IN:
			editor.set_font_scale(editor.font_scale + config::LAYOUT_METRICS.font_zoom_step);
			return;
		case ZOOM_OUT:
			editor.set_font_scale(editor.font_scale - config::LAYOUT_METRICS.font_zoom_step);
			return;
	}
	editor.active_tab().ensure_cursor_visible(lm);
}
