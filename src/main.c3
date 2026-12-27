module c3ed;
import std, libc, lsp;

const String WELCOME = `/* c3ed - Quick Reference

    F1 / Ctrl+Shift+P    All shortcuts
    Ctrl+O / Ctrl+P      Quick open file / path navigator
    Ctrl+Shift+F         Workspace grep search
    Ctrl+Shift+R         Document symbol outline
    F12                  Go to definition
    Shift+F12            Find references
    Ctrl+Alt+-           Go back
    F2                   Rename
    Ctrl+G               Go to line

    Ctrl+F / Ctrl+H      Find / Replace in file
    Alt+C                Toggle case sensitivity

    F5                   Run project (c3c run)
    Ctrl+F5              Run current file (c3c compile-run)
    Ctrl+Shift+B         Build project (c3c build)
    Ctrl+~               Toggle output / terminal panel
    Ctrl+Shift+M         Toggle problems panel
    F8                   Next problem

    Ctrl+Shift+Up/Down   Column multi-cursor
    Ctrl+D               Select next occurrence
    Ctrl+/               Toggle line comment
    Ctrl+Shift+D         Duplicate line
    Ctrl+Shift+I         Format file or selection
*/

module main;
import std;

fn int main(String[] args)
{
	io::printn("Hello from c3ed!");
	return 0;
}
`;

fn void update_list_picker(Editor* editor)
{
	ListPickerWidget{PickerItem}* picker = &editor.modal.picker;
	bool ctrl = editor.modifiers.ctrl;
	int wheel = (int)platform::get_mouse_wheel();
	if (platform::is_key_pressed_or_repeat(PAGE_UP)) picker.move_page(-1);
	if (platform::is_key_pressed_or_repeat(PAGE_DOWN)) picker.move_page(1);
	bool goes_up = platform::is_key_pressed_or_repeat(UP) || (ctrl && (platform::is_key_pressed(P) || platform::is_key_pressed(K)));
	bool goes_down = platform::is_key_pressed_or_repeat(DOWN) || (ctrl && (platform::is_key_pressed(N) || platform::is_key_pressed(J)));
	if (goes_up || wheel > 0) picker.move(-1);
	if (goes_down || wheel < 0) picker.move(1);
}

fn void toggle_case_sensitivity(Editor* editor, LayoutMetrics* lm)
{
	editor.modal.search_case_sensitive = !editor.modal.search_case_sensitive;
	editor.modal.update_cached_search_matches(editor.active_doc());
	find_from_current(&editor.modal, editor.active_tab(), lm);
}

fn void click_modal(Editor* editor, LayoutMetrics* lm)
{
	GfxPoint mouse = platform::get_mouse_pos();
	ModalLayout layout = editor.get_modal_layout(lm);
	HoverTarget target = editor.get_hover_target(lm);
	switch
	{
		case !ui::grow(layout.box, ui::MODAL_BORDER).contains_point(mouse):
			editor.cancel_modal();
		case target == CASE_TOGGLE:
			toggle_case_sensitivity(editor, lm);
		case target != NONE:
			answer_question(editor, target);
		case editor.modal.kind == REPLACE && layout.input.contains_point(mouse):
			editor.modal.focus_field = 0;
		case editor.modal.kind == REPLACE && layout.second_input.contains_point(mouse):
			editor.modal.focus_field = 1;
		case editor.modal.kind.has_list && layout.list.contains_point(mouse):
			int index = (mouse.y - layout.list.y) / layout.row_height + editor.modal.picker.scroll_offset;
			if (index >= editor.modal.picker.items.len()) return;
			editor.modal.picker.selected_index = index;
			open_picked_item(editor, lm);
	}
	editor.reset_cursor_blink();
}

fn void update_question(Editor* editor)
{
	bool goes_back = platform::is_key_pressed_or_repeat(LEFT) || (editor.modifiers.shift && platform::is_key_pressed_or_repeat(TAB));
	switch
	{
		case platform::is_key_pressed(Y):
			answer_question(editor, YES);
		case platform::is_key_pressed(N):
			answer_question(editor, NO);
		case platform::is_enter_pressed():
			answer_question(editor, editor.modal.choice);
		case goes_back:
			editor.modal.move_choice(-1);
		case platform::is_key_pressed_or_repeat(RIGHT) || platform::is_key_pressed_or_repeat(TAB):
			editor.modal.move_choice(1);
	}
}

<*
 Handles the keys and characters of the input with the focus.

 @param [&inout] editor
*>
fn void update_modal_input(Editor* editor, LayoutMetrics* lm)
{
	TextInputWidget* input = editor.modal.active_input();
	String old_text = input.view().tcopy();
	sz old_pos = input.cursor_pos;

	if (platform::is_key_pressed_or_repeat(LEFT)) input.cursor_pos = input.get_prev_pos();
	if (platform::is_key_pressed_or_repeat(RIGHT)) input.cursor_pos = input.get_next_pos();
	if (platform::is_key_pressed(HOME)) input.cursor_pos = 0;
	if (platform::is_key_pressed(END)) input.cursor_pos = input.view().len;
	if (platform::is_key_pressed_or_repeat(BACK_SPACE))
	{
		if (editor.modifiers.ctrl || editor.modifiers.alt)
		{
			input.delete_word_left();
		}
		else
		{
			input.backspace();
		}
	}
	if (platform::is_key_pressed_or_repeat(DELETE)) input.delete();
	while (try letter = platform::get_typed_char()) input.insert(letter);

	bool is_paste = (editor.modifiers.ctrl && platform::is_key_pressed(V)) || (editor.modifiers.shift && platform::is_key_pressed(INSERT));
	if (is_paste) request_paste(editor, input);
	if (editor.paste_input == input && editor.paste_modal == editor.modal.kind)
	{
		if (try pasted = platform::get_pasted_text()) input.insert(pasted.trim("\r\n"));
	}

	if (input.cursor_pos != old_pos) editor.reset_cursor_blink();
	if (input.view() == old_text) return;
	editor.reset_cursor_blink();
	switch (editor.modal.kind)
	{
		case FIND:
		case REPLACE:
			if (input != &editor.modal.input) break;
			editor.modal.update_cached_search_matches(editor.active_doc());
			find_from_current(&editor.modal, editor.active_tab(), lm);
		case QUICK_OPEN:
			update_quick_open_results(&editor.modal, &editor.workspace);
		case SYMBOL_OUTLINE:
			editor.modal.update_outline_results(editor.active_doc());
		case SHORTCUTS:
			editor.modal.update_shortcut_results();
		case GLOBAL_GREP:
			editor.modal.grep_dirty = true;
			editor.modal.grep_due_time = platform::get_time() + config::TIMING.grep_debounce_interval;
		default:
			break;
	}
}

fn void update_modal(Editor* editor, LayoutMetrics* lm)
{
	Tab* tab = editor.active_tab();
	ModalState* modal = &editor.modal;
	ModalKind kind = modal.kind;
	bool is_down = platform::is_key_pressed_or_repeat(DOWN);
	bool is_up = platform::is_key_pressed_or_repeat(UP);

	if (platform::is_key_pressed(ESCAPE))
	{
		editor.cancel_modal();
		return;
	}
	if (platform::is_mouse_pressed(LEFT)) click_modal(editor, lm);
	if (modal.kind != kind) return;
	if (kind.is_question)
	{
		update_question(editor);
		return;
	}
	if (kind.is_search && editor.modifiers.alt && platform::is_key_pressed(C)) toggle_case_sensitivity(editor, lm);

	switch (kind)
	{
		case GOTO_LINE:
			if (!platform::is_enter_pressed()) break;
			int line = modal.input.view().to_int() ?? 1;
			tab.goto(math::clamp(line, 1, tab.doc.get_total_lines()) - 1, 0, lm);
			modal.close();
		case FIND:
			bool goes_on = platform::is_enter_pressed() || platform::is_key_pressed(F3);
			if (is_down || is_up || goes_on) find_next(modal, tab, lm, reverse: is_up || (goes_on && editor.modifiers.shift));
		case REPLACE:
			switch
			{
				case platform::is_key_pressed(TAB) || is_up || is_down:
					modal.focus_field = 1 - modal.focus_field;
					editor.reset_cursor_blink();
				case platform::is_enter_pressed():
					if (editor.modifiers.ctrl || editor.modifiers.alt)
					{
						replace_all(modal, tab, lm);
					}
					else
					{
						replace_next(modal, tab, lm);
					}
				case platform::is_key_pressed(F3):
					find_next(modal, tab, lm, reverse: editor.modifiers.shift);
			}
		case QUICK_OPEN:
		case GLOBAL_GREP:
		case SYMBOL_OUTLINE:
		case SHORTCUTS:
			update_list_picker(editor);
			if (platform::is_enter_pressed()) open_picked_item(editor, lm);
		case SAVE_AS:
			if (platform::is_enter_pressed()) finish_save_as(editor);
		case RENAME:
			if (platform::is_enter_pressed()) request_rename(editor);
		default:
			break;
	}
	if (modal.kind != kind) return;

	update_modal_input(editor, lm);
	if (kind == GLOBAL_GREP && modal.grep_dirty && platform::get_time() >= modal.grep_due_time)
	{
		modal.grep_dirty = false;
		update_grep_results(modal, &editor.workspace);
	}
}

<*
 Handles the keys of the suggestions, the signature and the snippet.

 @return "True if a key was used"
*>
fn bool update_assist_keys(Editor* editor)
{
	bool is_escape = platform::is_key_pressed(ESCAPE);
	bool is_tab = platform::is_key_pressed(TAB);
	if (is_escape && editor.signature.is_active)
	{
		editor.close_signature();
		if (!editor.autocomplete.is_active) return true;
	}
	if (editor.autocomplete.is_active)
	{
		switch
		{
			case is_escape:
				editor.close_suggestions();
				return true;
			case platform::is_key_pressed_or_repeat(UP):
				editor.autocomplete.list.move(-1);
				return true;
			case platform::is_key_pressed_or_repeat(DOWN):
				editor.autocomplete.list.move(1);
				return true;
			case platform::is_key_pressed_or_repeat(PAGE_UP):
				editor.autocomplete.list.move_page(-1);
				return true;
			case platform::is_key_pressed_or_repeat(PAGE_DOWN):
				editor.autocomplete.list.move_page(1);
				return true;
			case is_tab || platform::is_enter_pressed():
				if (accept_suggestion(editor)) return true;
		}
	}
	if (is_escape) editor.snippet.stops.clear();
	return is_tab && editor.modifiers == (KeyModifiers){} && editor.goto_next_stop();
}

<* What a click at `pos` selects: nothing, a word or a line. *>
fn TextRange Editor.get_click_range(&self, BytePos pos)
{
	Document* doc = self.active_doc();
	switch (self.click_count)
	{
		case 2:
			return get_word_bounds(&doc.table, pos);
		case 3:
			int line = doc.get_line(pos);
			return { doc.get_line_start_of_line(line), doc.get_line_start_of_line(line + 1) };
		default:
			return { pos, pos };
	}
}

fn void click_text(Editor* editor, GfxPoint mouse, LayoutMetrics* lm)
{
	Document* doc = editor.active_doc();
	double now = platform::get_time();
	GfxPoint moved = mouse - editor.last_click_pos;
	bool is_near = (moved * moved).sum() < config::TIMING.double_click_dist_sq;
	bool continues = is_near && now - editor.last_click_time < config::TIMING.double_click_threshold;
	editor.click_count = continues ? editor.click_count % 3 + 1 : 1;
	editor.last_click_time = now;
	editor.last_click_pos = mouse;
	editor.mouse_down = true;

	editor.click_range = editor.get_click_range(editor.active_tab().get_text_pos(mouse, lm));
	bool extends = editor.click_count == 1 && editor.modifiers.shift;
	doc.select(extends ? doc.primary_cursor().anchor : editor.click_range.start, editor.click_range.end);
	if (!editor.modifiers.shift && !editor.modifiers.alt) doc.drop_other_cursors();
}

<* Holds `thumb` where the mouse is, or by its middle if the mouse is outside. *>
fn void Editor.grab_thumb(&self, IntRect thumb, int mouse_y)
{
	bool is_on_thumb = mouse_y >= thumb.y && mouse_y < thumb.y + thumb.height;
	self.drag_offset_y = is_on_thumb ? mouse_y - thumb.y : thumb.height / 2;
}

fn void click_editor(Editor* editor, GfxPoint mouse, LayoutMetrics* lm)
{
	Tab* tab = editor.active_tab();
	IntRect scrollbar = lm.scrollbar_rect;
	bool is_scrollable = tab.doc.get_total_lines() > lm.visible_lines;
	switch
	{
		case lm.is_on_panel_edge(mouse):
			editor.panel_resizing = true;
			editor.drag_offset_y = mouse.y - lm.terminal_rect.y;
			return;
		case lm.terminal_rect.contains_point(mouse):
			click_panel(editor, mouse, lm);
			return;
		case lm.get_panel_button().contains_point(mouse):
			TerminalPanel* panel = &editor.terminal;
			toggle_panel(panel, panel.view);
			if (panel.is_open && panel.view == PROBLEMS) request_problems(editor);
			return;
		case mouse.y >= lm.screen_h - lm.footer_height:
			IntRect button = lm.get_panel_button();
			if (mouse.x > button.x + button.width + lm.get_text_width(editor.get_file_label()) + 24) return;
			editor.ask_save_path();
		case mouse.y < lm.tab_bar_height:
			TabHit? hit = editor.get_tab_at(mouse, lm);
			if (catch hit) return;
			if (hit.is_close_button)
			{
				request_close_tab(editor, hit.index);
			}
			else
			{
				editor.activate_tab(hit.index);
			}
		case is_scrollable && mouse.x >= scrollbar.x - 4 && mouse.y < scrollbar.y + scrollbar.height:
			editor.scrollbar_dragging = true;
			editor.grab_thumb(tab.get_scrollbar_thumb(lm), mouse.y);
			drag_mouse(editor, mouse, lm);
		case lm.minimap_rect.contains_point(mouse):
			editor.minimap_dragging = true;
			editor.grab_thumb(tab.get_minimap_view(lm), mouse.y);
			drag_mouse(editor, mouse, lm);
		default:
			click_text(editor, mouse, lm);
	}
	editor.reset_cursor_blink();
}

<*
 Goes on with what the last click started.

 @param [&inout] editor
 @param [&in] lm
*>
fn void drag_mouse(Editor* editor, GfxPoint mouse, LayoutMetrics* lm)
{
	Tab* tab = editor.active_tab();
	bool is_scrollable = tab.doc.get_total_lines() > lm.visible_lines;
	switch
	{
		case editor.terminal.selecting:
			editor.terminal.sel_end = editor.terminal.get_line_col(mouse, lm);
			return;
		case editor.panel_resizing:
			int top = mouse.y - editor.drag_offset_y;
			editor.terminal.height = max(config::LAYOUT_METRICS.terminal_min_h, lm.screen_h - lm.footer_height - top);
			return;
		case editor.panel_scrollbar_dragging:
			drag_panel_scrollbar(editor, mouse.y - editor.drag_offset_y, lm);
			return;
		case editor.scrollbar_dragging && is_scrollable:
			tab.drag_scrollbar(mouse.y - editor.drag_offset_y, lm);
		case editor.minimap_dragging:
			tab.drag_minimap(mouse.y - editor.drag_offset_y, lm);
		case editor.mouse_down:
			BytePos pos = tab.get_text_pos(mouse, lm);
			TextRange range = editor.get_click_range(pos);
			bool is_forward = pos >= editor.click_range.start;
			switch
			{
				case editor.click_count == 1: tab.doc.select(tab.doc.primary_cursor().anchor, pos);
				case is_forward:            tab.doc.select(editor.click_range.start, range.end);
				default:                    tab.doc.select(editor.click_range.end, range.start);
			}
		default:
			return;
	}
	editor.reset_cursor_blink();
}

fn void update_mouse(Editor* editor, LayoutMetrics* lm)
{
	GfxPoint mouse = platform::get_mouse_pos();
	switch
	{
		case platform::is_mouse_pressed(MIDDLE):
			if (try hit = editor.get_tab_at(mouse, lm)) request_close_tab(editor, hit.index);
		case platform::is_mouse_pressed(LEFT):
			click_editor(editor, mouse, lm);
		case platform::is_mouse_down(LEFT):
			drag_mouse(editor, mouse, lm);
		default:
			if (editor.terminal.selecting) open_clicked_link(editor, lm);
			finish_selection(&editor.terminal);
			editor.mouse_down = false;
			editor.scrollbar_dragging = false;
			editor.minimap_dragging = false;
			editor.panel_scrollbar_dragging = false;
			editor.panel_resizing = false;
	}

	float wheel = platform::get_mouse_wheel();
	if (!wheel) return;
	Tab* tab = editor.active_tab();
	int lines = (int)wheel * config::LAYOUT_METRICS.scroll_wheel_lines;
	switch
	{
		case lm.terminal_rect.contains_point(mouse):
			scroll_panel_to(editor, editor.get_first_panel_row(lm) - lines, lm);
		case editor.modifiers.ctrl:
			editor.set_font_scale(editor.font_scale + math::sign(wheel) * config::LAYOUT_METRICS.font_zoom_step);
		case editor.modifiers.shift:
			tab.scroll_col = max(0, tab.scroll_col - (int)wheel * config::LAYOUT_METRICS.scroll_wheel_cols);
		default:
			tab.scroll_line = math::clamp(tab.scroll_line - lines, 0, tab.doc.get_total_lines() - 1);
	}
	editor.reset_cursor_blink();
}

<* If holding `key` does its command again and again. *>
fn bool Editor.is_repeating_key(&self, Key key)
{
	switch (key)
	{
		case LEFT:
		case RIGHT:
		case UP:
		case DOWN:
		case PAGE_UP:
		case PAGE_DOWN:
		case HOME:
		case END:
		case BACK_SPACE:
		case DELETE:
		case ENTER:
		case PAD_RETURN:
		case TAB:
			return true;
		case Z:
		case Y:
		case D:
		case R:
		case SPACE:
			return self.modifiers.ctrl;
		default:
			return false;
	}
}

fn void update_keys(Editor* editor, LayoutMetrics* lm)
{
	double now = platform::get_time();
	bool is_page_down = platform::is_key_down(PAGE_UP) || platform::is_key_down(PAGE_DOWN);
	if (platform::is_key_pressed(PAGE_UP) || platform::is_key_pressed(PAGE_DOWN)) editor.page_hold_start = now;
	editor.page_hold_timer = is_page_down ? (float)(now - editor.page_hold_start) : 0;

	for (int code = 1; code < gfx::GFX_KEYS; code++)
	{
		Key key = (Key)code;
		bool is_triggered = editor.is_repeating_key(key) ? platform::is_key_pressed_or_repeat(key) : platform::is_key_pressed(key);
		if (is_triggered) dispatch_command(editor, config::resolve_key_command(key, editor.modifiers), lm);
	}

	while (try letter = platform::get_typed_char())
	{
		editor.active_doc().insert_char(letter);
		editor.active_tab().ensure_cursor_visible(lm);
		if (!config::settings.autocomplete_enabled) continue;
		suggest(editor);
		if (letter == "(" || letter == ",") request_signature(editor);
	}
}

fn void update_editor(Editor* editor, LayoutMetrics* lm, float dt)
{
	editor.modifiers = {
		.shift = platform::is_shift_down(),
		.ctrl = platform::is_ctrl_down(),
		.alt = platform::is_alt_down()
	};
	editor.status_timer = max(0.0f, editor.status_timer - dt);
	editor.blink_timer += dt;
	if (editor.blink_timer >= config::TIMING.cursor_blink_interval)
	{
		editor.blink_timer -= config::TIMING.cursor_blink_interval;
		editor.cursor_visible = !editor.cursor_visible;
	}

	if (config::settings.file_watcher_enabled) poll_disk_changes(editor, dt);
	if (try text = platform::get_pasted_text()) editor.paste_into_tab(text, lm);
	if (editor.modal.kind != NONE)
	{
		update_modal(editor, lm);
		return;
	}
	if (update_assist_keys(editor)) return;
	update_mouse(editor, lm);
	if (editor.modal.kind == NONE) update_keys(editor, lm);
}

fn LayoutMetrics Editor.get_layout(&self, GfxSize screen)
{
	return ui::compute_layout(screen, self.font_scale, self.active_doc().get_total_lines(), self.terminal.is_open ? self.terminal.height : 0);
}

<* Handles input, then draws. If only the mouse moved, it draws only what that changed. *>
fn void update_and_draw(Editor* editor, bool only_mouse_moved) => @pool()
{
	show_terminal_output(&editor.terminal);
	update_backups(editor);
	GfxSize screen = platform::get_screen_size();
	bool is_minimized = !screen.x || !screen.y;
	if (is_minimized) return;

	Cursor old_cursor = *editor.active_doc().primary_cursor();
	sz old_len = editor.active_doc().table.len();
	int old_scroll_line = editor.active_tab().scroll_line;
	bool was_cursor_visible = editor.cursor_visible;
	sz old_hover_len = editor.hover.info.text.len;

	LayoutMetrics lm = editor.get_layout(screen);
	poll_lsp(editor, &lm);
	update_editor(editor, &lm, platform::get_frame_time());
	update_assist(editor, &lm);
	if (editor.modal.kind == NONE) editor.history.record(editor.active_doc());

	if (editor.active_doc().primary_cursor().pos != old_cursor.pos || editor.active_doc().table.len() != old_len)
	{
		editor.close_hover();
		editor.reset_cursor_blink();
	}

	lm = editor.get_layout(screen);
	HoverTarget hover = editor.get_hover_target(&lm);
	bool has_changed = platform::is_mouse_down(LEFT)
		|| hover != editor.modal.hover
		|| editor.active_doc().primary_cursor().pos != old_cursor.pos
		|| editor.active_doc().primary_cursor().anchor != old_cursor.anchor
		|| editor.active_tab().scroll_line != old_scroll_line
		|| editor.cursor_visible != was_cursor_visible
		|| editor.hover.info.text.len != old_hover_len;
	editor.modal.hover = hover;
	bool is_on_edge = editor.modal.kind == NONE && lm.is_on_panel_edge(platform::get_mouse_pos());
	platform::set_mouse_icon(is_on_edge || editor.panel_resizing ? RESIZE_NS : NORMAL);
	if (only_mouse_moved && editor.modal.kind.is_question && hover != NONE) editor.modal.choice = hover;
	if (only_mouse_moved && !has_changed) return;
	ui::render(editor, &lm);
}

const String USAGE = `Usage: c3ed [options] [folder] [files...]

Without files it opens the tabs of the last session in the folder, which is the current one by default.

Options:
  -h, --help   Show this help
  --wait       Keep the terminal until c3ed is closed`;

extern fn Pid_t setsid() @private @feat(!WIN32);
extern fn CInt dup2(Fd file, CInt target) @private @feat(!WIN32);

<* Runs c3ed again without a tie to the terminal. *>
fn void? start_detached(String[] args) @private @feat(!WIN32) => @pool()
{
	String program = get_executable_path()!;
	$if env::LINUX:
		// The process would be named after the link.
		program = path::treadlink(program)!;
	$endif
	List{String} command;
	command.tinit();
	command.push_all({ program, "--detached" });
	command.push_all(args);
	process::spawn(command.array_view(), INHERIT_ENV | INHERIT_STDIO)!;
}

<* Stops using the terminal, which until now showed the errors of the start. *>
fn void leave_terminal() @private @feat(!WIN32)
{
	File? nothing = file::open("/dev/null", "r+");
	if (catch nothing) return;
	for (CInt target = 0; target <= 2; target++) dup2(nothing.fd(), target);
	(void)nothing.close();
}

fn int main(String[] args)
{
	if (args.len > 1 && args[1] == "--lsp")
	{
		lsp::run_server();
		return 0;
	}

	if (array::contains(args, "-h") || array::contains(args, "--help"))
	{
		io::printn(USAGE);
		return 0;
	}

	bool is_detached;
	$if !$feat(WIN32):
		is_detached = args.len > 1 && args[1] == "--detached";
		if (is_detached)
		{
			args = args[1..];
			setsid();
		}
		else if (!array::contains(args, "--wait") && @ok(start_detached(args[1..])))
		{
			return 0;
		}
	$endif

	String folder;
	List{String} files;
	files.tinit();
	foreach (arg : args[1..])
	{
		if (arg == "--wait") continue;
		if (!file::is_dir(arg))
		{
			files.push(arg);
		}
		else if (!folder)
		{
			folder = arg;
		}
	}
	if (folder)
	{
		if (catch err = path::chdir(folder)) io::eprintfn("Cannot open the folder %s: %s", folder, err);
	}
	String workspace_dir = path::cwd(tmem) ?? ".";

	Editor editor;
	editor.init(workspace_dir);
	foreach (filepath : files) open_file(&editor, filepath);
	if (files.len()) editor.active_tab_index = 0;
	if (!files.len()) (void)load_session(&editor, workspace_dir);
	if (catch err = editor.backups.open(get_data_path(workspace_dir, "backup")))
	{
		editor.show_status(err == io::BUSY ? "NO BACKUPS: THE FOLDER IS OPEN IN ANOTHER C3ED" : string::tformat("NO BACKUPS: %s", err));
	}
	restore_backups(&editor);
	if (!editor.tabs.len()) editor.open_untitled(WELCOME);

	if (catch err = platform::init_window(1024, 600, "C3 Text Editor"))
	{
		io::eprintfn("Cannot open the window: %s", err);
		return 1;
	}
	if (catch err = font::init())
	{
		io::eprintfn("Cannot load the font: %s", err);
		return 1;
	}
	$if !$feat(WIN32):
		if (is_detached) leave_terminal();
	$endif
	start_lsp(&editor);

	update_and_draw(&editor, only_mouse_moved: false);
	while (!editor.should_exit)
	{
		bool only_mouse_moved = platform::wait_events(editor.time_to_next_update());
		if (platform::should_close()) editor.request_exit();
		update_and_draw(&editor, only_mouse_moved);
	}

	foreach (&tab : editor.tabs) tab.doc.discard_backup();
	save_session(&editor, workspace_dir);
	editor.free();
	font::free();
	return 0;
}
