module c3ed;
import std, lsp;

Editor editor;

const String WELCOME = `/* c3ed - Quick Reference

    Ctrl+O / Ctrl+P      Quick open file / path navigator
    Ctrl+Shift+F         Workspace grep search
    Ctrl+Shift+R         Document symbol outline
    F12                  Go to definition
    Ctrl+G               Go to line

    Ctrl+F / Ctrl+H      Find / Replace in file
    Alt+C                Toggle case sensitivity

    F5                   Run project (c3c run)
    Ctrl+F5              Run current file (c3c compile-run)
    Ctrl+Shift+B         Build project (c3c build)
    Ctrl+~               Toggle output / terminal panel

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

fn void Editor.update_list_picker(&self)
{
	ListPickerWidget{PickerItem}* picker = &self.modal.picker;
	bool ctrl = self.modifiers.ctrl;
	int wheel = (int)platform::get_mouse_wheel();
	if (platform::is_key_pressed_or_repeat(PAGE_UP)) picker.move_page(-1);
	if (platform::is_key_pressed_or_repeat(PAGE_DOWN)) picker.move_page(1);
	bool goes_up = platform::is_key_pressed_or_repeat(UP) || (ctrl && (platform::is_key_pressed(P) || platform::is_key_pressed(K)));
	bool goes_down = platform::is_key_pressed_or_repeat(DOWN) || (ctrl && (platform::is_key_pressed(N) || platform::is_key_pressed(J)));
	if (goes_up || wheel > 0) picker.move(-1);
	if (goes_down || wheel < 0) picker.move(1);
}

fn void Editor.toggle_case_sensitivity(&self, LayoutMetrics* lm)
{
	self.modal.search_case_sensitive = !self.modal.search_case_sensitive;
	self.modal.update_cached_search_matches(self.active_doc());
	self.modal.find_from_current(self.active_tab(), lm);
}

fn void Editor.click_modal(&self, LayoutMetrics* lm)
{
	GfxPoint mouse = platform::get_mouse_pos();
	ModalLayout layout = self.get_modal_layout(lm);
	HoverTarget target = self.get_hover_target(lm);
	switch
	{
		case !ui::grow(layout.box, ui::MODAL_BORDER).contains_point(mouse):
			self.cancel_modal();
		case target == CASE_TOGGLE:
			self.toggle_case_sensitivity(lm);
		case target != NONE:
			self.answer(target);
		case self.modal.kind == REPLACE && layout.input.contains_point(mouse):
			self.modal.focus_field = 0;
		case self.modal.kind == REPLACE && layout.second_input.contains_point(mouse):
			self.modal.focus_field = 1;
		case self.modal.kind.has_list && layout.list.contains_point(mouse):
			int index = (mouse.y - layout.list.y) / layout.row_height + self.modal.picker.scroll_offset;
			if (index >= self.modal.picker.items.len()) return;
			self.modal.picker.selected_index = index;
			self.open_picked_item(lm);
	}
	self.reset_cursor_blink();
}

fn void Editor.update_question(&self)
{
	bool goes_back = platform::is_key_pressed_or_repeat(LEFT) || (self.modifiers.shift && platform::is_key_pressed_or_repeat(TAB));
	switch
	{
		case platform::is_key_pressed(Y):
			self.answer(YES);
		case platform::is_key_pressed(N):
			self.answer(NO);
		case platform::is_enter_pressed():
			self.answer(self.modal.choice);
		case goes_back:
			self.modal.move_choice(-1);
		case platform::is_key_pressed_or_repeat(RIGHT) || platform::is_key_pressed_or_repeat(TAB):
			self.modal.move_choice(1);
	}
}

<* Handles the keys and characters of the input with the focus. *>
fn void Editor.update_modal_input(&self, LayoutMetrics* lm)
{
	TextInputWidget* input = self.modal.active_input();
	String old_text = input.view().tcopy();
	sz old_pos = input.cursor_pos;

	if (platform::is_key_pressed_or_repeat(LEFT)) input.cursor_pos = input.get_prev_pos();
	if (platform::is_key_pressed_or_repeat(RIGHT)) input.cursor_pos = input.get_next_pos();
	if (platform::is_key_pressed(HOME)) input.cursor_pos = 0;
	if (platform::is_key_pressed(END)) input.cursor_pos = input.view().len;
	if (platform::is_key_pressed_or_repeat(BACK_SPACE))
	{
		self.modifiers.ctrl || self.modifiers.alt ? input.delete_word_left() : input.backspace();
	}
	if (platform::is_key_pressed_or_repeat(DELETE)) input.delete();
	while (try letter = platform::get_typed_char()) input.insert(letter);

	bool is_paste = (self.modifiers.ctrl && platform::is_key_pressed(V)) || (self.modifiers.shift && platform::is_key_pressed(INSERT));
	if (is_paste) self.request_paste(input);
	if (self.paste_input == input && self.paste_modal == self.modal.kind)
	{
		if (try pasted = platform::get_pasted_text()) input.insert(pasted.trim("\r\n"));
	}

	if (input.cursor_pos != old_pos) self.reset_cursor_blink();
	if (input.view() == old_text) return;
	self.reset_cursor_blink();
	switch (self.modal.kind)
	{
		case FIND:
		case REPLACE:
			if (input != &self.modal.input) break;
			self.modal.update_cached_search_matches(self.active_doc());
			self.modal.find_from_current(self.active_tab(), lm);
		case QUICK_OPEN:
			self.modal.update_quick_open_results(&self.workspace);
		case SYMBOL_OUTLINE:
			self.modal.update_outline_results(self.active_doc());
		case GLOBAL_GREP:
			self.modal.grep_dirty = true;
			self.modal.grep_due_time = platform::get_time() + config::TIMING.grep_debounce_interval;
		default:
			break;
	}
}

fn void Editor.update_modal(&self, LayoutMetrics* lm)
{
	Tab* tab = self.active_tab();
	ModalState* modal = &self.modal;
	ModalKind kind = modal.kind;
	bool is_down = platform::is_key_pressed_or_repeat(DOWN);
	bool is_up = platform::is_key_pressed_or_repeat(UP);

	if (platform::is_key_pressed(ESCAPE))
	{
		self.cancel_modal();
		return;
	}
	if (platform::is_mouse_pressed(LEFT)) self.click_modal(lm);
	if (modal.kind != kind) return;
	if (kind.is_question)
	{
		self.update_question();
		return;
	}
	if (kind.is_search && self.modifiers.alt && platform::is_key_pressed(C)) self.toggle_case_sensitivity(lm);

	switch (kind)
	{
		case GOTO_LINE:
			if (!platform::is_enter_pressed()) break;
			int line = modal.input.view().to_int() ?? 1;
			tab.goto(math::clamp(line, 1, tab.doc.get_total_lines()) - 1, 0, lm);
			modal.close();
		case FIND:
			bool goes_on = platform::is_enter_pressed() || platform::is_key_pressed(F3);
			if (is_down || is_up || goes_on) modal.find_next(tab, lm, reverse: is_up || (goes_on && self.modifiers.shift));
		case REPLACE:
			switch
			{
				case platform::is_key_pressed(TAB) || is_up || is_down:
					modal.focus_field = 1 - modal.focus_field;
					self.reset_cursor_blink();
				case platform::is_enter_pressed():
					self.modifiers.ctrl || self.modifiers.alt ? modal.replace_all(tab, lm) : modal.replace_next(tab, lm);
				case platform::is_key_pressed(F3):
					modal.find_next(tab, lm, reverse: self.modifiers.shift);
			}
		case QUICK_OPEN:
		case GLOBAL_GREP:
		case SYMBOL_OUTLINE:
			self.update_list_picker();
			if (platform::is_enter_pressed()) self.open_picked_item(lm);
		case SAVE_AS:
			if (platform::is_enter_pressed()) self.finish_save_as();
		default:
			break;
	}
	if (modal.kind != kind) return;

	self.update_modal_input(lm);
	if (kind == GLOBAL_GREP && modal.grep_dirty && platform::get_time() >= modal.grep_due_time)
	{
		modal.grep_dirty = false;
		modal.update_grep_results(&self.workspace);
	}
}

<*
 Handles the keys of the suggestions, the signature and the snippet.

 @return "True if a key was used"
*>
fn bool Editor.update_assist_keys(&self)
{
	bool is_escape = platform::is_key_pressed(ESCAPE);
	bool is_tab = platform::is_key_pressed(TAB);
	if (is_escape && self.signature.is_active)
	{
		self.close_signature();
		if (!self.autocomplete.is_active) return true;
	}
	if (self.autocomplete.is_active)
	{
		switch
		{
			case is_escape:
				self.close_suggestions();
				return true;
			case platform::is_key_pressed_or_repeat(UP):
				self.autocomplete.list.move(-1);
				return true;
			case platform::is_key_pressed_or_repeat(DOWN):
				self.autocomplete.list.move(1);
				return true;
			case platform::is_key_pressed_or_repeat(PAGE_UP):
				self.autocomplete.list.move_page(-1);
				return true;
			case platform::is_key_pressed_or_repeat(PAGE_DOWN):
				self.autocomplete.list.move_page(1);
				return true;
			case is_tab || platform::is_enter_pressed():
				if (self.accept_suggestion()) return true;
		}
	}
	if (is_escape) self.snippet.stops.clear();
	return is_tab && self.modifiers == (KeyModifiers){} && self.goto_next_stop();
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

fn void Editor.click_text(&self, GfxPoint mouse, LayoutMetrics* lm)
{
	Document* doc = self.active_doc();
	double now = platform::get_time();
	GfxPoint moved = mouse - self.last_click_pos;
	bool is_near = (moved * moved).sum() < config::TIMING.double_click_dist_sq;
	bool continues = is_near && now - self.last_click_time < config::TIMING.double_click_threshold;
	self.click_count = continues ? self.click_count % 3 + 1 : 1;
	self.last_click_time = now;
	self.last_click_pos = mouse;
	self.mouse_down = true;

	self.click_range = self.get_click_range(self.active_tab().get_text_pos(mouse, lm));
	bool extends = self.click_count == 1 && self.modifiers.shift;
	doc.select(extends ? doc.primary_cursor().anchor : self.click_range.start, self.click_range.end);
	if (!self.modifiers.shift && !self.modifiers.alt) doc.drop_other_cursors();
}

<* Holds `thumb` where the mouse is, or by its middle if the mouse is outside. *>
fn void Editor.grab_thumb(&self, IntRect thumb, int mouse_y)
{
	bool is_on_thumb = mouse_y >= thumb.y && mouse_y < thumb.y + thumb.height;
	self.drag_offset_y = is_on_thumb ? mouse_y - thumb.y : thumb.height / 2;
}

fn void Editor.click(&self, GfxPoint mouse, LayoutMetrics* lm)
{
	Tab* tab = self.active_tab();
	IntRect scrollbar = lm.scrollbar_rect;
	bool is_scrollable = tab.doc.get_total_lines() > lm.visible_lines;
	switch
	{
		case lm.terminal_rect.contains_point(mouse):
			self.terminal.selecting = true;
			self.terminal.sel_start = self.terminal.get_line_col(mouse, lm);
			self.terminal.sel_end = self.terminal.sel_start;
			return;
		case mouse.y >= lm.screen_h - lm.footer_height:
			if (mouse.x > lm.get_text_width(self.get_file_label()) + 24) return;
			self.ask_save_path();
		case mouse.y < lm.tab_bar_height:
			TabHit? hit = self.get_tab_at(mouse, lm);
			if (catch hit) return;
			hit.is_close_button ? self.request_close_tab(hit.index) : self.activate_tab(hit.index);
		case is_scrollable && mouse.x >= scrollbar.x - 4 && mouse.y < scrollbar.y + scrollbar.height:
			self.scrollbar_dragging = true;
			self.grab_thumb(tab.get_scrollbar_thumb(lm), mouse.y);
			self.drag(mouse, lm);
		case lm.minimap_rect.contains_point(mouse):
			self.minimap_dragging = true;
			self.grab_thumb(tab.get_minimap_view(lm), mouse.y);
			self.drag(mouse, lm);
		default:
			self.click_text(mouse, lm);
	}
	self.reset_cursor_blink();
}

<*
 Goes on with what the last click started.

 @param [&in] lm
*>
fn void Editor.drag(&self, GfxPoint mouse, LayoutMetrics* lm)
{
	Tab* tab = self.active_tab();
	bool is_scrollable = tab.doc.get_total_lines() > lm.visible_lines;
	switch
	{
		case self.terminal.selecting:
			self.terminal.sel_end = self.terminal.get_line_col(mouse, lm);
			return;
		case self.scrollbar_dragging && is_scrollable:
			tab.drag_scrollbar(mouse.y - self.drag_offset_y, lm);
		case self.minimap_dragging:
			tab.drag_minimap(mouse.y - self.drag_offset_y, lm);
		case self.mouse_down:
			BytePos pos = tab.get_text_pos(mouse, lm);
			TextRange range = self.get_click_range(pos);
			bool is_forward = pos >= self.click_range.start;
			switch
			{
				case self.click_count == 1: tab.doc.select(tab.doc.primary_cursor().anchor, pos);
				case is_forward:            tab.doc.select(self.click_range.start, range.end);
				default:                    tab.doc.select(self.click_range.end, range.start);
			}
		default:
			return;
	}
	self.reset_cursor_blink();
}

fn void Editor.update_mouse(&self, LayoutMetrics* lm)
{
	GfxPoint mouse = platform::get_mouse_pos();
	switch
	{
		case platform::is_mouse_pressed(MIDDLE):
			if (try hit = self.get_tab_at(mouse, lm)) self.request_close_tab(hit.index);
		case platform::is_mouse_pressed(LEFT):
			self.click(mouse, lm);
		case platform::is_mouse_down(LEFT):
			self.drag(mouse, lm);
		default:
			self.terminal.finish_selection();
			self.mouse_down = false;
			self.scrollbar_dragging = false;
			self.minimap_dragging = false;
	}

	float wheel = platform::get_mouse_wheel();
	if (!wheel) return;
	Tab* tab = self.active_tab();
	int lines = (int)wheel * config::LAYOUT_METRICS.scroll_wheel_lines;
	switch
	{
		case lm.terminal_rect.contains_point(mouse):
			int last_line = self.terminal.get_last_line();
			self.terminal.scroll_line = math::clamp(self.terminal.scroll_line - lines, 0, last_line);
			self.terminal.auto_scroll = self.terminal.scroll_line == last_line;
		case self.modifiers.ctrl:
			self.set_font_scale(self.font_scale + math::sign(wheel) * config::LAYOUT_METRICS.font_zoom_step);
		case self.modifiers.shift:
			tab.scroll_col = max(0, tab.scroll_col - (int)wheel * config::LAYOUT_METRICS.scroll_wheel_cols);
		default:
			tab.scroll_line = math::clamp(tab.scroll_line - lines, 0, tab.doc.get_total_lines() - 1);
	}
	self.reset_cursor_blink();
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

fn void Editor.update_keys(&self, LayoutMetrics* lm)
{
	double now = platform::get_time();
	bool is_page_down = platform::is_key_down(PAGE_UP) || platform::is_key_down(PAGE_DOWN);
	if (platform::is_key_pressed(PAGE_UP) || platform::is_key_pressed(PAGE_DOWN)) self.page_hold_start = now;
	self.page_hold_timer = is_page_down ? (float)(now - self.page_hold_start) : 0;

	for (int code = 1; code < gfx::GFX_KEYS; code++)
	{
		Key key = (Key)code;
		bool is_triggered = self.is_repeating_key(key) ? platform::is_key_pressed_or_repeat(key) : platform::is_key_pressed(key);
		if (is_triggered) self.dispatch_command(config::resolve_key_command(key, self.modifiers), lm);
	}

	while (try letter = platform::get_typed_char())
	{
		self.active_doc().insert_char(letter);
		self.active_tab().ensure_cursor_visible(lm);
		if (!config::settings.autocomplete_enabled) continue;
		self.suggest();
		if (letter == "(" || letter == ",") self.request_signature();
	}
}

fn void Editor.update(&self, LayoutMetrics* lm, float dt)
{
	self.modifiers = {
		.shift = platform::is_shift_down(),
		.ctrl = platform::is_ctrl_down(),
		.alt = platform::is_alt_down()
	};
	self.status_timer = max(0.0f, self.status_timer - dt);
	self.blink_timer += dt;
	if (self.blink_timer >= config::TIMING.cursor_blink_interval)
	{
		self.blink_timer -= config::TIMING.cursor_blink_interval;
		self.cursor_visible = !self.cursor_visible;
	}

	if (config::settings.file_watcher_enabled) self.poll_disk_changes(dt);
	if (try text = platform::get_pasted_text()) self.paste_into_tab(text, lm);
	if (self.modal.kind != NONE)
	{
		self.update_modal(lm);
		return;
	}
	if (self.update_assist_keys()) return;
	self.update_mouse(lm);
	if (self.modal.kind == NONE) self.update_keys(lm);
}

fn LayoutMetrics Editor.get_layout(&self, GfxSize screen)
{
	return ui::compute_layout(screen, self.font_scale, self.active_doc().get_total_lines(), self.terminal.is_open);
}

<* Handles input, then draws. If only the mouse moved, it draws only what that changed. *>
fn void Editor.update_and_draw(&self, bool only_mouse_moved) => @pool()
{
	GfxSize screen = platform::get_screen_size();
	bool is_minimized = !screen.x || !screen.y;
	if (is_minimized) return;

	BytePos old_pos = self.active_doc().primary_cursor().pos;
	sz old_len = self.active_doc().table.len();
	sz[9] old_mouse_state = self.mouse_state();

	LayoutMetrics lm = self.get_layout(screen);
	self.poll_lsp(&lm);
	self.update(&lm, platform::get_frame_time());
	self.update_assist(&lm);

	if (self.active_doc().primary_cursor().pos != old_pos || self.active_doc().table.len() != old_len)
	{
		self.close_hover();
		self.reset_cursor_blink();
	}

	lm = self.get_layout(screen);
	HoverTarget hover = self.get_hover_target(&lm);
	self.modal.hover = hover;
	if (only_mouse_moved && self.modal.kind.is_question && hover != NONE) self.modal.choice = hover;
	if (only_mouse_moved && self.mouse_state() == old_mouse_state) return;
	ui::render(self, &lm);
}

fn int main(String[] args)
{
	if (args.len > 1 && args[1] == "--lsp")
	{
		lsp::run_server();
		return 0;
	}

	String folder;
	List{String} files;
	files.tinit();
	foreach (arg : args[1..])
	{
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

	editor.init(workspace_dir);
	foreach (filepath : files) editor.open_file(filepath);
	if (files.len()) editor.active_tab_index = 0;
	if (!files.len()) (void)editor.load_session(workspace_dir);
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
	editor.start_lsp();

	editor.update_and_draw(only_mouse_moved: false);
	while (!editor.should_exit)
	{
		bool only_mouse_moved = platform::wait_events(editor.time_to_next_update());
		if (platform::should_close()) editor.request_exit();
		editor.update_and_draw(only_mouse_moved);
	}

	editor.save_session(workspace_dir);
	editor.free();
	font::free();
	platform::close_window();
	return 0;
}
