module c3ed::config;
import std, c3ed::platform;

alias Color = char[<4>];

struct Theme
{
	Color bg;
	Color header_bg;
	Color tab_bg;
	Color tab_active_bg;
	Color tab_border;
	Color footer_bg;
	Color gutter_bg;
	Color gutter_border;
	Color line_highlight;
	Color text;
	Color text_bright;
	Color text_muted;
	Color tab_guide;
	Color indent_guide;
	Color indent_guide_active;
	Color header_muted;
	Color accent_blue;
	Color accent_green;
	Color accent_yellow;
	Color accent_red;
	Color selection_bg;
	Color cursor;
	Color scrollbar;
	Color scrollbar_act;
	Color git_added;
	Color git_modified;
	Color git_deleted;
	Color squiggle_error;
	Color squiggle_warn;
	Color minimap_bg;
	Color minimap_viewport;
	Color panel_bg;
	Color popup_bg;
	Color popup_border;
	Color popup_selected;
}

const Theme DEFAULT_THEME = {
	.bg                  = { 15, 23, 42, 255 },
	.header_bg           = { 30, 41, 59, 255 },
	.tab_bg              = { 20, 29, 47, 255 },
	.tab_active_bg       = { 15, 23, 42, 255 },
	.tab_border          = { 51, 65, 85, 255 },
	.footer_bg           = { 30, 41, 59, 255 },
	.gutter_bg           = { 15, 23, 42, 255 },
	.gutter_border       = { 51, 65, 85, 255 },
	.line_highlight      = { 30, 41, 59, 160 },
	.text                = { 226, 232, 240, 255 },
	.text_bright         = { 248, 250, 252, 255 },
	.text_muted          = { 100, 116, 139, 255 },
	.tab_guide           = { 71, 85, 105, 65 },
	.indent_guide        = { 51, 65, 85, 90 },
	.indent_guide_active = { 56, 189, 248, 180 },
	.header_muted        = { 148, 163, 184, 255 },
	.accent_blue         = { 56, 189, 248, 255 },
	.accent_green        = { 74, 222, 128, 255 },
	.accent_yellow       = { 250, 204, 21, 255 },
	.accent_red          = { 248, 113, 113, 255 },
	.selection_bg        = { 3, 105, 161, 255 },
	.cursor              = { 56, 189, 248, 255 },
	.scrollbar           = { 71, 85, 105, 180 },
	.scrollbar_act       = { 56, 189, 248, 220 },
	.git_added           = { 74, 222, 128, 255 },
	.git_modified        = { 250, 204, 21, 255 },
	.git_deleted         = { 248, 113, 113, 255 },
	.squiggle_error      = { 248, 113, 113, 230 },
	.squiggle_warn       = { 250, 204, 21, 230 },
	.minimap_bg          = { 10, 16, 30, 200 },
	.minimap_viewport    = { 56, 189, 248, 35 },
	.panel_bg            = { 12, 18, 34, 255 },
	.popup_bg            = { 24, 33, 52, 255 },
	.popup_border        = { 56, 189, 248, 200 },
	.popup_selected      = { 3, 105, 161, 220 }
};

struct LayoutMetricsConfig
{
	int gutter_padding_right;
	int gutter_border_w;
	int gutter_base_margin;
	int gutter_min_digits;
	int text_padding_x;
	int text_padding_y;
	int scrollbar_w;
	int scrollbar_min_thumb_h;
	int minimap_margin_right;
	int minimap_line_h;
	int minimap_min_thumb_h;
	float min_font_scale;
	float max_font_scale;
	float font_zoom_step;
	int scroll_wheel_lines;
	int scroll_wheel_cols;
	int modal_min_w;
	int modal_wide_min_w;
	int modal_list_h;
	int modal_input_box_h_min;
	int modal_input_box_padding;
	int modal_padding_x;
	int modal_padding_y;
	int modal_row_h_min;
	int terminal_min_h;
	int terminal_default_h;
	int popup_max_rows;
	int tab_min_w_gap;
	int tab_extra_padding;
}

const LayoutMetricsConfig LAYOUT_METRICS = {
	.gutter_padding_right    = 8,
	.gutter_border_w         = 2,
	.gutter_base_margin      = 10,
	.gutter_min_digits       = 4,
	.text_padding_x          = 8,
	.text_padding_y          = 6,
	.scrollbar_w             = 10,
	.scrollbar_min_thumb_h   = 20,
	.minimap_margin_right    = 14,
	.minimap_line_h          = 2,
	.minimap_min_thumb_h     = 16,
	.min_font_scale          = 0.4f,
	.max_font_scale          = 4.0f,
	.font_zoom_step          = 0.1f,
	.scroll_wheel_lines      = 3,
	.scroll_wheel_cols       = 7,
	.modal_min_w             = 560,
	.modal_wide_min_w        = 760,
	.modal_list_h            = 420,
	.modal_input_box_h_min   = 28,
	.modal_input_box_padding = 12,
	.modal_padding_x         = 16,
	.modal_padding_y         = 14,
	.modal_row_h_min         = 24,
	.terminal_min_h          = 100,
	.terminal_default_h      = 220,
	.popup_max_rows          = 8,
	.tab_min_w_gap           = 40,
	.tab_extra_padding       = 16
};

struct TimingConfig
{
	float cursor_blink_interval;
	double double_click_threshold;
	int double_click_dist_sq;
	double grep_debounce_interval;
	float status_duration;
	float file_watcher_interval;
	float page_hold_multiplier;
	int max_page_speed;
}

const TimingConfig TIMING = {
	.cursor_blink_interval  = 0.5f,
	.double_click_threshold = 0.35,
	.double_click_dist_sq   = 100,
	.grep_debounce_interval = 0.18,
	.status_duration        = 2.0f,
	.file_watcher_interval  = 1.0f,
	.page_hold_multiplier   = 5.0f,
	.max_page_speed         = 10
};

struct EditorSettings
{
	int tab_size;
	bool show_indent_guides;
	bool show_git_gutter;
	bool show_minimap;
	int minimap_width;
	bool autocomplete_enabled;
	bool auto_close_brackets;
	bool file_watcher_enabled;
	float font_scale;
}

const EditorSettings DEFAULT_SETTINGS = {
	.tab_size                    = 4,
	.show_indent_guides          = true,
	.show_git_gutter             = true,
	.show_minimap                = true,
	.minimap_width               = 68,
	.autocomplete_enabled        = true,
	.auto_close_brackets         = true,
	.file_watcher_enabled        = true,
	.font_scale                  = 1.0f
};

EditorSettings settings = DEFAULT_SETTINGS;
Theme theme = DEFAULT_THEME;

enum EditorCommand
{
	NONE,
	MOVE_LEFT,
	MOVE_RIGHT,
	MOVE_UP,
	MOVE_DOWN,
	MOVE_WORD_LEFT,
	MOVE_WORD_RIGHT,
	MOVE_LINE_START,
	MOVE_LINE_END,
	MOVE_FILE_START,
	MOVE_FILE_END,
	PAGE_UP,
	PAGE_DOWN,
	JUMP_MATCHING_BRACKET,
	ADD_CURSOR_ABOVE,
	ADD_CURSOR_BELOW,
	ADD_NEXT_OCCURRENCE,
	SELECT_ALL,
	SELECT_TO_TOP,
	SELECT_TO_BOTTOM,
	CLEAR_SELECTION,
	INSERT_TAB,
	OUTDENT,
	BACKSPACE,
	DELETE,
	DELETE_WORD_LEFT,
	DELETE_WORD_RIGHT,
	ENTER,
	DUPLICATE_LINE,
	DELETE_LINE,
	MOVE_LINE_UP,
	MOVE_LINE_DOWN,
	TOGGLE_COMMENT,
	FORMAT,
	TO_UPPERCASE,
	TO_LOWERCASE,
	COPY,
	CUT,
	PASTE,
	UNDO,
	REDO,
	OPEN_FIND,
	OPEN_REPLACE,
	FIND_NEXT,
	FIND_PREV,
	OPEN_QUICK_OPEN,
	OPEN_GLOBAL_GREP,
	OPEN_GOTO_LINE,
	OPEN_SYMBOL_OUTLINE,
	GOTO_NEXT_SYMBOL,
	GOTO_DEFINITION,
	TRIGGER_AUTOCOMPLETE,
	BUILD_PROJECT,
	COMPILE_THIS_FILE,
	RUN_PROJECT,
	RUN_THIS_FILE,
	TOGGLE_TERMINAL,
	NEW_TAB,
	CLOSE_TAB,
	NEXT_TAB,
	PREV_TAB,
	TAB_1,
	TAB_2,
	TAB_3,
	TAB_4,
	TAB_5,
	TAB_6,
	TAB_7,
	TAB_8,
	TAB_9,
	SAVE_FILE,
	SAVE_AS,
	QUIT,
	ZOOM_IN,
	ZOOM_OUT
}

bitstruct KeyModifiers : uint
{
	bool shift;
	bool ctrl;
	bool alt;
}

struct KeyBinding
{
	EditorCommand command;
	Key key;
	KeyModifiers mods;
}

const KeyBinding[*] KEYBINDINGS = {
	{ NEW_TAB, T, { .ctrl } },
	{ CLOSE_TAB, W, { .ctrl } },
	{ NEXT_TAB, TAB, { .ctrl } },
	{ PREV_TAB, TAB, { .ctrl, .shift } },
	{ TAB_1, NUM1, { .alt } },
	{ TAB_2, NUM2, { .alt } },
	{ TAB_3, NUM3, { .alt } },
	{ TAB_4, NUM4, { .alt } },
	{ TAB_5, NUM5, { .alt } },
	{ TAB_6, NUM6, { .alt } },
	{ TAB_7, NUM7, { .alt } },
	{ TAB_8, NUM8, { .alt } },
	{ TAB_9, NUM9, { .alt } },
	{ BUILD_PROJECT, B, { .ctrl, .shift } },
	{ COMPILE_THIS_FILE, F5, { .ctrl, .shift } },
	{ RUN_PROJECT, F5, { } },
	{ RUN_THIS_FILE, F5, { .ctrl } },
	{ TOGGLE_TERMINAL, BACKTICK, { .ctrl } },
	{ SAVE_FILE, S, { .ctrl } },
	{ SAVE_AS, S, { .ctrl, .shift } },
	{ QUIT, Q, { .ctrl } },
	{ OPEN_FIND, F, { .ctrl } },
	{ OPEN_REPLACE, H, { .ctrl } },
	{ OPEN_GLOBAL_GREP, F, { .ctrl, .shift } },
	{ OPEN_QUICK_OPEN, O, { .ctrl } },
	{ OPEN_QUICK_OPEN, P, { .ctrl } },
	{ OPEN_GOTO_LINE, G, { .ctrl } },
	{ GOTO_NEXT_SYMBOL, R, { .ctrl } },
	{ OPEN_SYMBOL_OUTLINE, R, { .ctrl, .shift } },
	{ FIND_NEXT, F3, { } },
	{ FIND_PREV, F3, { .shift } },
	{ GOTO_DEFINITION, F12, { } },
	{ TRIGGER_AUTOCOMPLETE, SPACE, { .ctrl } },
	{ UNDO, Z, { .ctrl } },
	{ REDO, Y, { .ctrl } },
	{ REDO, Z, { .ctrl, .shift } },
	{ COPY, C, { .ctrl } },
	{ CUT, X, { .ctrl } },
	{ PASTE, V, { .ctrl } },
	{ PASTE, INSERT, { .shift } },
	{ SELECT_ALL, A, { .ctrl } },
	{ ADD_NEXT_OCCURRENCE, D, { .ctrl } },
	{ ADD_CURSOR_ABOVE, UP, { .ctrl, .shift } },
	{ ADD_CURSOR_BELOW, DOWN, { .ctrl, .shift } },
	{ DUPLICATE_LINE, D, { .ctrl, .shift } },
	{ DELETE_LINE, K, { .ctrl, .shift } },
	{ TOGGLE_COMMENT, SLASH, { .ctrl } },
	{ TOGGLE_COMMENT, M, { .ctrl } },
	{ FORMAT, I, { .ctrl, .shift } },
	{ TO_LOWERCASE, U, { .ctrl } },
	{ TO_UPPERCASE, U, { .ctrl, .shift } },
	{ JUMP_MATCHING_BRACKET, B, { .ctrl } },
	{ JUMP_MATCHING_BRACKET, BACK_SLASH, { .ctrl, .shift } },
	{ MOVE_LINE_UP, UP, { .alt } },
	{ MOVE_LINE_DOWN, DOWN, { .alt } },
	{ SELECT_TO_TOP, HOME, { .ctrl, .shift } },
	{ SELECT_TO_BOTTOM, END, { .ctrl, .shift } },
	{ MOVE_FILE_START, HOME, { .ctrl } },
	{ MOVE_FILE_END, END, { .ctrl } },
	{ MOVE_WORD_LEFT, LEFT, { .ctrl } },
	{ MOVE_WORD_RIGHT, RIGHT, { .ctrl } },
	{ DELETE_WORD_LEFT, BACK_SPACE, { .ctrl } },
	{ DELETE_WORD_RIGHT, DELETE, { .ctrl } },
	{ MOVE_LEFT, LEFT, { } },
	{ MOVE_RIGHT, RIGHT, { } },
	{ MOVE_UP, UP, { } },
	{ MOVE_DOWN, DOWN, { } },
	{ MOVE_LINE_START, HOME, { } },
	{ MOVE_LINE_END, END, { } },
	{ PAGE_UP, PAGE_UP, { } },
	{ PAGE_DOWN, PAGE_DOWN, { } },
	{ BACKSPACE, BACK_SPACE, { } },
	{ DELETE, DELETE, { } },
	{ ENTER, ENTER, { } },
	{ ENTER, PAD_RETURN, { } },
	{ INSERT_TAB, TAB, { } },
	{ OUTDENT, TAB, { .shift } },
	{ CLEAR_SELECTION, ESCAPE, { } },
	{ ZOOM_IN, EQUAL, { .ctrl } },
	{ ZOOM_IN, PAD_PLUS, { .ctrl } },
	{ ZOOM_OUT, MINUS, { .ctrl } },
	{ ZOOM_OUT, PAD_MINUS, { .ctrl } }
};

fn EditorCommand get_bound_command(Key key, KeyModifiers mods) @private
{
	foreach (&binding : KEYBINDINGS)
	{
		if (binding.key == key && binding.mods == mods) return binding.command;
	}
	return NONE;
}

<* The command of a key. With Shift, a key without its own binding moves or deletes as it does without. *>
fn EditorCommand resolve_key_command(Key key, KeyModifiers mods)
{
	EditorCommand command = get_bound_command(key, mods);
	if (command != NONE || !mods.shift) return command;

	mods.shift = false;
	command = get_bound_command(key, mods);
	switch (command)
	{
		case MOVE_LEFT:
		case MOVE_RIGHT:
		case MOVE_UP:
		case MOVE_DOWN:
		case MOVE_WORD_LEFT:
		case MOVE_WORD_RIGHT:
		case MOVE_LINE_START:
		case MOVE_LINE_END:
		case PAGE_UP:
		case PAGE_DOWN:
		case DELETE_WORD_LEFT:
		case DELETE_WORD_RIGHT:
		case BACKSPACE:
		case DELETE:
		case ENTER:
			return command;
		default:
			return NONE;
	}
}
