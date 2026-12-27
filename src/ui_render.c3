module c3ed::ui;
import std, c3ed, lsp @norecurse;

struct TextInputWidget
{
	DString buffer;
	sz cursor_pos;
	int scroll_col;
}

fn String TextInputWidget.view(&self) => self.buffer.str_view();

fn void TextInputWidget.set_text(&self, String text)
{
	self.buffer.clear();
	self.scroll_col = 0;
	self.replace(0, 0, text);
}

<* Replaces the text from `start` to `end` and puts the cursor after it. *>
fn void TextInputWidget.replace(&self, sz start, sz end, String text)
{
	if (end > start) self.buffer.delete(start, end - start);
	self.buffer.insert_at(start, text);
	self.cursor_pos = start + text.len;
}

fn void TextInputWidget.insert(&self, String text) => self.replace(self.cursor_pos, self.cursor_pos, text);
fn void TextInputWidget.backspace(&self) => self.replace(self.get_prev_pos(), self.cursor_pos, "");
fn void TextInputWidget.delete(&self) => self.replace(self.cursor_pos, self.get_next_pos(), "");
fn void TextInputWidget.delete_word_left(&self) => self.replace(self.get_prev_word_pos(), self.cursor_pos, "");

fn sz TextInputWidget.get_prev_pos(&self)
{
	String text = self.view();
	sz pos = max(self.cursor_pos - 1, 0);
	while (pos > 0 && conv::is_cont(text[pos])) pos--;
	return pos;
}

fn sz TextInputWidget.get_next_pos(&self)
{
	String text = self.view();
	sz pos = min(self.cursor_pos + 1, text.len);
	while (pos < text.len && conv::is_cont(text[pos])) pos++;
	return pos;
}

fn sz TextInputWidget.get_prev_word_pos(&self)
{
	String text = self.view();
	sz pos = self.cursor_pos;
	while (pos > 0 && !c3ed::is_word_char(text[pos - 1])) pos--;
	while (pos > 0 && c3ed::is_word_char(text[pos - 1])) pos--;
	return pos;
}

struct ListPickerWidget <ItemType>
{
	List{ItemType} items;
	int selected_index;
	int scroll_offset;
	int visible_rows;
}

fn void ListPickerWidget.clear(&self)
{
	self.items.clear();
	self.selected_index = 0;
	self.scroll_offset = 0;
}

<* Keeps the selection in the list and on screen. *>
fn void ListPickerWidget.ensure_visible(&self)
{
	int count = (int)self.items.len();
	self.selected_index = math::clamp(self.selected_index, 0, max(0, count - 1));
	self.scroll_offset = math::clamp(self.scroll_offset, self.selected_index - self.visible_rows + 1, self.selected_index);
	self.scroll_offset = math::clamp(self.scroll_offset, 0, max(0, count - self.visible_rows));
}

<* There must be one. *>
fn ItemType* ListPickerWidget.get_selected(&self) => &self.items[self.selected_index];

<* Selects the next item, or the previous one if `step` is -1, going around the end. *>
fn void ListPickerWidget.move(&self, int step)
{
	int count = (int)self.items.len();
	if (!count) return;
	self.selected_index = (self.selected_index + step + count) % count;
	self.ensure_visible();
}

<* Goes a page down, or up if `step` is -1. *>
fn void ListPickerWidget.move_page(&self, int step)
{
	self.selected_index += step * self.visible_rows;
	self.scroll_offset += step * self.visible_rows;
	self.ensure_visible();
}

struct LayoutMetrics
{
	int char_width;
	int char_height;
	int line_height;

	int screen_w;
	int screen_h;

	int tab_bar_height;
	int tab_close_width;
	int footer_height;
	int gutter_width;
	int text_start_x;
	int text_start_y;

	int editor_w;
	int editor_h;
	int visible_lines;
	int visible_cols;
	int terminal_rows;

	IntRect editor_rect;
	IntRect scrollbar_rect;
	<* Without width if it is off. *>
	IntRect minimap_rect;
	<* Without height if it is closed. *>
	IntRect terminal_rect;
	<* Where its first line starts. *>
	GfxPoint terminal_text;
}

fn int LayoutMetrics.get_text_width(&self, String text) => (int)conv::utf8_codepoints(text) * self.char_width;

fn LayoutMetrics compute_layout(GfxSize screen, float font_scale, int total_lines, bool terminal_open)
{
	const CONFIG = config::LAYOUT_METRICS;
	font::ensure_font_scale(font_scale);
	int char_width = font::get_char_width();
	int char_height = font::get_char_height();
	int line_height = font::get_line_height();

	int tab_bar_height = char_height + 2 * max(4, (int)math::round(6 * font_scale));
	int footer_height = char_height + 2 * max(4, (int)math::round(5 * font_scale));
	int terminal_height = terminal_open ? min(CONFIG.terminal_default_h, max(CONFIG.terminal_min_h, screen.y / 2)) : 0;

	int terminal_y = screen.y - footer_height - terminal_height;

	int digits = CONFIG.gutter_min_digits;
	for (int rest = total_lines / 10_000; rest > 0; rest /= 10) digits++;
	int gutter_width = digits * char_width + CONFIG.gutter_padding_right + CONFIG.gutter_border_w + CONFIG.gutter_base_margin;
	int text_start_x = gutter_width + CONFIG.text_padding_x;
	int text_start_y = tab_bar_height + CONFIG.text_padding_y;

	int minimap_w = config::settings.show_minimap ? config::settings.minimap_width : 0;
	int editor_w = screen.x - text_start_x - minimap_w - 18;
	int editor_h = screen.y - tab_bar_height - footer_height - terminal_height;
	int text_height = editor_h - 2 * CONFIG.text_padding_y;

	return {
		.char_width = char_width,
		.char_height = char_height,
		.line_height = line_height,
		.screen_w = screen.x,
		.screen_h = screen.y,
		.tab_bar_height = tab_bar_height,
		.tab_close_width = 2 * char_width + 10,
		.footer_height = footer_height,
		.gutter_width = gutter_width,
		.text_start_x = text_start_x,
		.text_start_y = text_start_y,
		.editor_w = editor_w,
		.editor_h = editor_h,
		.visible_lines = max(1, text_height / line_height),
		.visible_cols = max(1, (editor_w - CONFIG.text_padding_x) / char_width),
		.terminal_rows = max(1, (terminal_height - line_height - 8) / line_height),
		.editor_rect = { text_start_x, text_start_y, editor_w, text_height },
		.scrollbar_rect = { screen.x - CONFIG.scrollbar_w - 2, tab_bar_height, CONFIG.scrollbar_w, editor_h },
		.minimap_rect = { screen.x - minimap_w - CONFIG.minimap_margin_right, tab_bar_height, minimap_w, editor_h },
		.terminal_rect = { 0, terminal_y, screen.x, terminal_height },
		.terminal_text = { 14, terminal_y + line_height + 8 }
	};
}

<*
 Where a column of the text is on screen.

 @param [&in] lm
*>
fn int Tab.get_x(&self, int col, LayoutMetrics* lm) => lm.text_start_x + (col - self.scroll_col) * lm.char_width;
<*
 Where the top of a line is on screen.

 @param [&in] lm
*>
fn int Tab.get_y(&self, int line, LayoutMetrics* lm) => lm.text_start_y + (line - self.scroll_line) * lm.line_height;

const int MODAL_BORDER = 4;

<* `box` with `margin` more at every side. *>
fn IntRect grow(IntRect box, int margin)
{
	return { box.x - margin, box.y - margin, box.width + 2 * margin, box.height + 2 * margin };
}

<* Draws a box with a frame around it. *>
fn void draw_panel(IntRect box, Color frame_color, Color fill, int frame) @local
{
	platform::draw_rect(...grow(box, frame).v, frame_color);
	platform::draw_rect(...box.v, fill);
}

struct ButtonColors @local
{
	Color fill;
	Color hover_text;
	Color text;
	Color hover_border;
	Color border;
}

fn void draw_button(String label, IntRect box, LayoutMetrics* lm, bool is_hovered, ButtonColors colors) @local
{
	platform::draw_rect(...box.v, is_hovered ? colors.fill : config::theme.bg);
	platform::draw_rect_lines(...box.v, is_hovered ? colors.hover_border : colors.border);
	int text_x = box.x + (box.width - lm.get_text_width(label)) / 2;
	int text_y = box.y + (box.height - lm.char_height) / 2;
	font::draw_text(label, text_x, text_y, is_hovered ? colors.hover_text : colors.text);
}

fn void draw_input(TextInputWidget* input, IntRect box, LayoutMetrics* lm, Color border, bool show_cursor) @local
{
	int cursor_col = (int)conv::utf8_codepoints(input.view()[:input.cursor_pos]);
	int visible_cols = max(1, (box.width - 16) / lm.char_width);
	input.scroll_col = math::clamp(input.scroll_col, max(0, cursor_col - visible_cols + 1), cursor_col);

	platform::draw_rect(...box.v, config::theme.bg);
	platform::draw_rect_lines(...box.v, border);

	platform::begin_scissor(box.x + 2, box.y, box.width - 4, box.height);
	int text_x = box.x + 8 - input.scroll_col * lm.char_width;
	int text_y = box.y + (box.height - lm.char_height) / 2;
	font::draw_text(input.view(), text_x, text_y, config::theme.text_bright);
	if (show_cursor) platform::draw_rect(text_x + cursor_col * lm.char_width, text_y, 2, lm.char_height, config::theme.cursor);
	platform::end_scissor();
}

const int MESSAGE_GAP @local = 4;
const char MESSAGE_ALPHA @local = 170;

fn Color get_severity_color(DiagnosticSeverity severity) @local
{
	switch (severity)
	{
		case ERROR:   return config::theme.squiggle_error;
		case WARNING: return config::theme.squiggle_warn;
		default:      return config::theme.text_muted;
	}
}

fn Color get_git_color(GitLineStatus status) @local
{
	switch (status)
	{
		case NONE:     return {};
		case ADDED:    return config::theme.git_added;
		case MODIFIED: return config::theme.git_modified;
		case DELETED:  return config::theme.git_deleted;
	}
}

const int INFO_PADDING @local = 6;

<* Text broken into rows. *>
struct InfoBox @local
{
	PopupText content;
	List{String} rows;
	int width;
	int height;
}

fn InfoBox wrap_info(PopupText content, int max_cols, LayoutMetrics* lm) @local
{
	const int MAX_ROWS = 16;
	InfoBox box = { .content = content };
	box.rows.tinit(MAX_ROWS);
	int text_width = 0;
	Splitter lines = content.text.tokenize_all("\n");
	while (try line = lines.next() && box.rows.len() < MAX_ROWS)
	{
		do
		{
			sz len = min(line.len, max_cols);
			if (len < line.len) len = (line[:len].rindex_of_char(' ') + 1) ?? len;
			while (len < line.len && conv::is_cont(line[len])) len++;
			box.rows.push(line[:len]);
			text_width = max(text_width, lm.get_text_width(line[:len]));
			line = line[len..];
		}
		while (line && box.rows.len() < MAX_ROWS);
	}
	box.width = text_width + 2 * INFO_PADDING;
	box.height = (int)box.rows.len() * lm.line_height + 2 * INFO_PADDING;
	return box;
}

<* `highlight` is a part of the text. *>
fn void InfoBox.draw(&self, int x, int y, LayoutMetrics* lm, String highlight = "")
{
	draw_panel({ x, y, self.width, self.height }, config::theme.popup_border, config::theme.popup_bg, frame: 1);
	foreach (int i, row : self.rows)
	{
		int row_y = y + INFO_PADDING + i * lm.line_height;
		TokenType[] row_tokens = self.content.tokens[row.ptr - self.content.text.ptr:row.len];
		int run_x = x + INFO_PADDING;
		for (sz start = 0, sz end = 0; start < row.len; start = end)
		{
			while (end < row.len && row_tokens[end] == row_tokens[start]) end++;
			font::draw_text(row[start..end - 1], run_x, row_y, row_tokens[start].color);
			run_x += lm.get_text_width(row[start..end - 1]);
		}
		if (!highlight || highlight.ptr < row.ptr || highlight.ptr + highlight.len > row.ptr + row.len) continue;
		int highlight_x = x + INFO_PADDING + lm.get_text_width(row[:highlight.ptr - row.ptr]);
		font::draw_text(highlight, highlight_x, row_y, config::theme.accent_yellow);
	}
}

<*
 Draws `content` in a box above the text line at `y`, or below it if it does not fit.

 @param [&in] lm
*>
fn void draw_info(PopupText content, int x, int y, LayoutMetrics* lm, String highlight = "") @local
{
	InfoBox box = wrap_info(content, math::clamp((lm.editor_w - 2 * INFO_PADDING) / lm.char_width, 20, 100), lm);
	x = max(4, min(x, lm.screen_w - lm.minimap_rect.width - box.width - 20));
	int top = y - box.height - 4;
	if (top < lm.tab_bar_height) top = y + lm.line_height + 4;
	box.draw(x, top, lm, highlight);
}

fn void draw_match(int x, int y, int width, int height, bool is_start, bool is_end) @local
{
	const Color FILL = { 250, 204, 21, 95 };
	const Color BORDER = { 250, 204, 21, 200 };
	platform::draw_rect(x, y, width, height, FILL);
	platform::draw_line(x, y, x + width, y, BORDER);
	platform::draw_line(x, y + height - 1, x + width, y + height - 1, BORDER);
	if (is_start) platform::draw_line(x, y, x, y + height, BORDER);
	if (is_end) platform::draw_line(x + width - 1, y, x + width - 1, y + height, BORDER);
}

fn void draw_modal(Editor* ed, LayoutMetrics* lm) @local
{
	ModalState* modal = &ed.modal;
	ModalLayout layout = ed.get_modal_layout(lm);
	IntRect box = layout.box;
	Theme* theme = &config::theme;

	draw_panel(box, theme.gutter_border, theme.header_bg, frame: MODAL_BORDER);
	if (modal.hover == CASE_TOGGLE)
	{
		platform::draw_rect(...layout.case_toggle.v, theme.selection_bg);
		platform::draw_rect_lines(...layout.case_toggle.v, theme.accent_blue);
	}
	font::draw_text(ed.get_modal_prompt(), layout.input.x, box.y + config::LAYOUT_METRICS.modal_padding_y, theme.accent_blue);

	if (modal.kind.is_question)
	{
		draw_button("[Y] Yes", layout.buttons[0], lm, modal.choice == YES, {
			.fill = theme.accent_green,
			.hover_text = theme.bg,
			.text = theme.accent_green,
			.hover_border = theme.accent_green,
			.border = theme.accent_green
		});
		draw_button("[N] No", layout.buttons[1], lm, modal.choice == NO, {
			.fill = theme.accent_red,
			.hover_text = theme.bg,
			.text = theme.accent_red,
			.hover_border = theme.accent_red,
			.border = theme.gutter_border
		});
		draw_button("[Esc] Cancel", layout.buttons[2], lm, modal.choice == CANCEL, {
			.fill = theme.selection_bg,
			.hover_text = theme.text_bright,
			.text = theme.text_muted,
			.hover_border = theme.accent_blue,
			.border = theme.gutter_border
		});
		return;
	}
	if (modal.kind == REPLACE)
	{
		bool is_first = modal.focus_field == 0;
		draw_input(&modal.input, layout.input, lm, is_first ? theme.accent_blue : theme.gutter_border, is_first && ed.cursor_visible);
		draw_input(&modal.replace_input, layout.second_input, lm, is_first ? theme.gutter_border : theme.accent_blue, !is_first && ed.cursor_visible);
		return;
	}
	draw_input(&modal.input, layout.input, lm, theme.gutter_border, ed.cursor_visible);
	if (!modal.kind.has_list) return;

	IntRect list = layout.list;
	platform::draw_rect(...list.v, theme.bg);
	platform::draw_rect_lines(...list.v, theme.gutter_border);
	platform::begin_scissor(...list.v);
	modal.picker.visible_rows = layout.rows;
	modal.picker.ensure_visible();
	int first = modal.picker.scroll_offset;
	for (int i = first; i < min(first + layout.rows, modal.picker.items.len()); i++)
	{
		int row_y = list.y + (i - first) * layout.row_height + 2;
		bool is_selected = i == modal.picker.selected_index;
		if (is_selected) platform::draw_rect(list.x + 2, row_y - 1, list.width - 4, layout.row_height - 2, theme.selection_bg);
		int text_y = row_y + (layout.row_height - lm.char_height) / 2;
		font::draw_text(modal.picker.items[i].label, list.x + 8, text_y, is_selected ? theme.text_bright : theme.text);
	}
	platform::end_scissor();
}

fn void draw_tab_bar(Editor* ed, LayoutMetrics* lm) @local
{
	Theme* theme = &config::theme;
	int height = lm.tab_bar_height;
	platform::draw_rect(0, 0, lm.screen_w, height, theme.tab_bg);
	platform::draw_rect(0, height - 1, lm.screen_w, 1, theme.tab_border);

	int x = 0;
	int text_y = (height - lm.char_height) / 2;
	foreach (int i, &tab : ed.tabs)
	{
		bool is_active = i == ed.active_tab_index;
		String title = c3ed::get_tab_title(i, &tab.doc);
		int width = c3ed::get_tab_width(title, x, lm);
		if (!width) break;

		platform::draw_rect(x, 0, width, height, is_active ? theme.tab_active_bg : theme.tab_bg);
		platform::draw_rect(x + width - 1, 0, 1, height, theme.tab_border);
		if (is_active) platform::draw_rect(x, 0, width, 2, theme.accent_blue);

		platform::begin_scissor(x + 8, 0, width - lm.tab_close_width - 8, height);
		font::draw_text(title, x + 8, text_y, is_active ? theme.text_bright : theme.text_muted);
		platform::end_scissor();

		int close_x = x + width - lm.tab_close_width + (lm.tab_close_width - lm.char_width) / 2;
		font::draw_char('x', close_x, text_y, is_active ? theme.text : theme.text_muted);
		x += width;
	}
}

<*
 The line numbers and the git marks.

 @param [&inout] tab
 @param [&in] lm
*>
fn void draw_gutter(Tab* tab, int start_line, int end_line, int cursor_line, LayoutMetrics* lm) @local
{
	const CONFIG = config::LAYOUT_METRICS;
	int border_x = lm.gutter_width - CONFIG.gutter_border_w;
	platform::draw_rect(0, lm.tab_bar_height, border_x, lm.editor_h, config::theme.gutter_bg);
	platform::draw_rect(border_x, lm.tab_bar_height, CONFIG.gutter_border_w, lm.editor_h, config::theme.gutter_border);

	for (int line = start_line; line < end_line; line++)
	{
		int y = tab.get_y(line, lm);
		int mark_x = border_x - 5;
		GitLineStatus status = tab.doc.git.get_status(line);
		switch (status)
		{
			case NONE:
				break;
			case ADDED:
			case MODIFIED:
				platform::draw_rect(mark_x, y, 3, lm.line_height, get_git_color(status));
			case DELETED:
				platform::draw_triangle({ mark_x, y }, { mark_x, y + 6 }, { mark_x + 5, y + 3 }, get_git_color(status));
		}
		String number = string::tformat("%d", line + 1);
		Color color = line == cursor_line ? config::theme.accent_blue : config::theme.text_muted;
		font::draw_text(number, border_x - 14 - lm.get_text_width(number), y, color);
	}
}

struct OpenBrace @local
{
	int line;
	BytePos pos;
}

<* A vertical line from each `{` to its `}`, if they are close to what is on screen. *>
fn void draw_scope_guides(Tab* tab, int start_line, int end_line, int cursor_line, LayoutMetrics* lm) @local
{
	const LINES_AROUND = 64;
	const BYTES_AFTER = 16 * 1024;
	Document* doc = &tab.doc;
	int line = max(0, start_line - LINES_AROUND);
	BytePos start = doc.get_line_start_of_line(line);
	BytePos last_open = doc.get_line_start_of_line(end_line + LINES_AROUND);
	List{OpenBrace} braces;
	braces.tinit();
	foreach (i, c : doc.table.get_slice(start, last_open + BYTES_AFTER))
	{
		BytePos pos = start + i;
		switch (c)
		{
			case '\n':
				line++;
			case '{':
				braces.push({ line, pos });
			case '}':
				OpenBrace? open = braces.pop();
				if (catch open) break;
				int top = max(open.line + 1, start_line);
				int bottom = min(line, end_line + 1);
				if (open.pos >= last_open || open.line == line || bottom < top) break;
				BytePos line_end = doc.get_line_end_of_line(open.line);
				int col = doc.get_col(doc.get_line_start_of_line(open.line) + doc.get_indent(line_end).len);
				int x = tab.get_x(col, lm) + lm.char_width / 2;
				bool is_active = cursor_line >= open.line && cursor_line <= line;
				platform::draw_line(x, tab.get_y(top, lm), x, tab.get_y(bottom, lm), is_active ? config::theme.indent_guide_active : config::theme.indent_guide);
		}
	}
}

<* The code with its selections and matches. *>
fn void draw_code(Editor* ed, Tab* tab, int start_line, int end_line, LayoutMetrics* lm) @local
{
	Document* doc = &tab.doc;
	BytePos start = doc.get_line_start_of_line(start_line);
	BytePos end = doc.get_line_end_of_line(end_line - 1);
	String text = doc.table.get_slice(start, end);
	TokenType[] tokens = mem::talloc_array(TokenType, text.len);
	doc.get_token_types(start, tokens);

	String query = ed.modal.kind.is_search ? ed.modal.input.view() : "";
	BytePos[] matches = doc.table.find_all(query, ed.modal.search_case_sensitive, start, end);

	int line = start_line;
	int col = 0;
	sz char_len;
	for (sz offset = 0; offset <= text.len; offset += char_len)
	{
		bool is_text_end = offset == text.len;
		bool is_line_end = is_text_end || text[offset] == '\n';
		char_len = 1;
		while (offset + char_len < text.len && conv::is_cont(text[offset + char_len])) char_len++;

		BytePos pos = start + offset;
		int x = tab.get_x(col, lm);
		int y = tab.get_y(line, lm);
		int next_col = is_line_end ? col + 1 : c3ed::get_next_col(col, text[offset]);
		int width = (next_col - col) * lm.char_width;
		bool is_visible = x + width >= lm.text_start_x && x < lm.screen_w;
		bool is_selected = pos < doc.table.len() && doc.is_selected(pos, pos + char_len);
		col = next_col;

		if (is_line_end)
		{
			if (is_selected && is_visible && x >= lm.text_start_x) platform::draw_rect(x, y, width, lm.line_height, config::theme.selection_bg);
			line++;
			col = 0;
			continue;
		}
		while (matches && matches[0] + query.len <= pos) matches = matches[1..];
		if (!is_visible || !width) continue;

		bool is_match = matches && matches[0] <= pos;
		if (is_selected)
		{
			platform::draw_rect(x, y, width, lm.line_height, config::theme.selection_bg);
		}
		else if (is_match)
		{
			draw_match(x, y, width, lm.line_height, matches[0] == pos, matches[0] + query.len == pos + char_len);
		}
		bool is_marked = is_selected || is_match;
		if (text[offset] == '\t')
		{
			if (!is_marked) font::draw_tab_guide(x, y, width / lm.char_width, config::theme.tab_guide);
			continue;
		}
		sz read_len = char_len;
		Char32 codepoint = conv::utf8_to_char32(&text[offset], &read_len) ?? text[offset];
		font::draw_char(codepoint, x, y, is_marked ? config::theme.text_bright : tokens[offset].color);
	}
}

<* Underlines the diagnostics and shows the worst one of each line after its code. *>
fn void draw_diagnostics(Editor* ed, Tab* tab, int start_line, int end_line, LayoutMetrics* lm) @local
{
	Document* doc = &tab.doc;
	int line_count = end_line - start_line;
	Diagnostic*[] worst = mem::temp_array(Diagnostic*, line_count);
	foreach (&diagnostic : ed.workspace.diagnostics.items)
	{
		int line = (int)diagnostic.range.start.line;
		if (diagnostic.uri != doc.uri || line < start_line || line >= end_line) continue;
		bool is_one_line = diagnostic.range.end.line == line;
		int start_col = doc.get_col(doc.get_pos_from_lsp(diagnostic.range.start));
		int end_col = doc.get_col(is_one_line ? doc.get_pos_from_lsp(diagnostic.range.end) : doc.get_line_end_of_line(line));

		int y = tab.get_y(line + 1, lm) - 2;
		Color color = get_severity_color(diagnostic.severity);
		for (int x = tab.get_x(start_col, lm); x < tab.get_x(max(start_col + 1, end_col), lm); x += 4)
		{
			platform::draw_line(x, y, x + 2, y - 2, color);
			platform::draw_line(x + 2, y - 2, x + 4, y, color);
		}
		Diagnostic** shown = &worst[line - start_line];
		if (!*shown || diagnostic.severity < (*shown).severity) *shown = diagnostic;
	}

	foreach (int i, diagnostic : worst)
	{
		if (!diagnostic) continue;
		int line = start_line + i;
		int end_col = doc.get_col(doc.get_line_end_of_line(line));
		Color color = get_severity_color(diagnostic.severity);
		color.a = MESSAGE_ALPHA;
		Splitter lines = diagnostic.message.tokenize("\n");
		font::draw_text(lines.next() ?? "", tab.get_x(end_col + MESSAGE_GAP, lm), tab.get_y(line, lm), color);
	}
}

fn void draw_minimap(Editor* ed, Tab* tab, LayoutMetrics* lm) @local
{
	const LINE_HEIGHT = config::LAYOUT_METRICS.minimap_line_h;
	const GIT_WIDTH = 4;
	const GIT_MIN_HEIGHT = 4;
	const CODE_X = GIT_WIDTH + 2;
	Document* doc = &tab.doc;
	IntRect area = lm.minimap_rect;
	int total_lines = doc.get_total_lines();
	platform::draw_rect(...area.v, config::theme.minimap_bg);

	int scrolled = tab.get_minimap_scroll(lm);
	int top = area.y - scrolled;

	platform::begin_scissor(...area.v);
	int first = scrolled / LINE_HEIGHT;
	for (int line = first; line < min(total_lines, first + area.height / LINE_HEIGHT + 1); line++)
	{
		int y = top + line * LINE_HEIGHT;
		int line_len = (int)(doc.get_line_end_of_line(line) - doc.get_line_start_of_line(line));
		int width = min(line_len / 2, area.width - CODE_X - 2);
		if (width) platform::draw_rect(area.x + CODE_X, y, width, LINE_HEIGHT, config::theme.text_muted);
	}
	if (ed.modal.kind.is_search)
	{
		foreach (line : ed.modal.cached_match_lines)
		{
			platform::draw_rect(area.x, top + line * LINE_HEIGHT, area.width, 2, config::theme.accent_yellow);
		}
	}

	IntRect view = tab.get_minimap_view(lm);
	platform::draw_rect(...view.v, config::theme.minimap_viewport);
	platform::draw_rect_lines(...view.v, config::theme.accent_blue);
	foreach (&hunk : doc.git.hunks)
	{
		int height = max(GIT_MIN_HEIGHT, hunk.line_count * LINE_HEIGHT);
		platform::draw_rect(area.x, top + hunk.line_start * LINE_HEIGHT, GIT_WIDTH, height, get_git_color(hunk.status));
	}
	platform::end_scissor();
}

fn void draw_scrollbar(Editor* ed, Tab* tab, LayoutMetrics* lm) @local
{
	Document* doc = &tab.doc;
	IntRect track = lm.scrollbar_rect;
	IntRect thumb = tab.get_scrollbar_thumb(lm);
	platform::draw_rect(...track.v, config::theme.header_bg);
	platform::draw_rect(track.x + 1, thumb.y, track.width - 2, thumb.height, ed.scrollbar_dragging ? config::theme.scrollbar_act : config::theme.scrollbar);

	int total_lines = doc.get_total_lines();
	foreach (&hunk : doc.git.hunks) draw_tick(track, hunk.line_start, total_lines, get_git_color(hunk.status));
	if (ed.modal.kind.is_search)
	{
		foreach (line : ed.modal.cached_match_lines) draw_tick(track, line, total_lines, config::theme.accent_yellow);
	}
	foreach (&diagnostic : ed.workspace.diagnostics.items)
	{
		if (diagnostic.uri != doc.uri) continue;
		draw_tick(track, (int)diagnostic.range.start.line, total_lines, get_severity_color(diagnostic.severity));
	}
}

<* Marks a line on the scrollbar. *>
fn void draw_tick(IntRect track, int line, int total_lines, Color color) @local
{
	platform::draw_rect(track.x, track.y + (int)((float)line / total_lines * track.height), track.width, 2, color);
}

struct SuggestionTag @local
{
	String text;
	Color color;
}

fn SuggestionTag get_suggestion_tag(CompletionItemKind kind) @local
{
	switch (kind)
	{
		case FUNCTION:   return { "[fn]", config::theme.accent_blue };
		case METHOD:     return { "[method]", config::theme.accent_blue };
		case FIELD:      return { "[field]", config::theme.accent_blue };
		case STRUCT:     return { "[struct]", config::theme.accent_green };
		case INTERFACE:  return { "[iface]", config::theme.accent_green };
		case CLASS:      return { "[type]", config::theme.accent_green };
		case ENUM:       return { "[enum]", config::theme.accent_green };
		case ENUMMEMBER: return { "[value]", config::theme.accent_yellow };
		case CONSTANT:   return { "[const]", config::theme.accent_yellow };
		case MODULE:     return { "[module]", config::theme.accent_yellow };
		case KEYWORD:    return { "[key]", config::theme.accent_red };
		case TEXT:       return { "[word]", config::theme.text_muted };
		default:         return { "[var]", config::theme.text_muted };
	}
}

<*
 Draws the suggestions below the line of the cursor at `x`, `y`, or above it if they do not fit.

 @param [&inout] autocomplete
 @param [&in] lm
*>
fn void draw_suggestions(Autocomplete* autocomplete, int x, int y, LayoutMetrics* lm) @local
{
	const TAG_COLS = 9;
	const MIN_COLS = 36;
	const MAX_COLS = 80;
	const PADDING = 6;
	ListPickerWidget{Suggestion}* list = &autocomplete.list;
	int row_height = lm.char_height + 6;
	int rows = min(list.visible_rows, (int)list.items.len());
	int height = rows * row_height + 8;

	int label_width = 0;
	int detail_width = 0;
	foreach (&item : list.items)
	{
		label_width = max(label_width, lm.get_text_width(item.label));
		detail_width = max(detail_width, lm.get_text_width(item.detail));
	}
	int label_x = PADDING + TAG_COLS * lm.char_width;
	int detail_x = label_x + label_width + 2 * lm.char_width;
	int max_width = min(MAX_COLS * lm.char_width, lm.screen_w / 2);
	int width = math::clamp(detail_x + detail_width + PADDING, min(MIN_COLS * lm.char_width, max_width), max_width);

	x = max(4, min(x, lm.screen_w - width - 20));
	int top = y + lm.line_height;
	bool is_above = top + height > lm.screen_h - lm.footer_height;
	if (is_above) top = y - height;

	draw_panel({ x, top, width, height }, config::theme.popup_border, config::theme.popup_bg, frame: 2);
	platform::begin_scissor(x + 2, top, width - 4, height);
	for (int row = 0; row < rows; row++)
	{
		int index = list.scroll_offset + row;
		int row_y = top + 4 + row * row_height;
		bool is_selected = index == list.selected_index;
		if (is_selected) platform::draw_rect(x + 2, row_y, width - 4, row_height, config::theme.popup_selected);
		Suggestion* item = &list.items[index];
		SuggestionTag tag = get_suggestion_tag(item.kind);
		font::draw_text(tag.text, x + PADDING, row_y + 2, tag.color);
		font::draw_text(item.label, x + label_x, row_y + 2, config::theme.text_bright);
		font::draw_text(item.detail, x + detail_x, row_y + 2, is_selected ? config::theme.text : config::theme.text_muted);
	}
	platform::end_scissor();

	Suggestion* selected = list.get_selected();
	if (selected.info.text) draw_beside(selected.info, { x, top, width, height }, is_above, lm);
}

<*
 Draws `content` on the right of `area`, or on the left if there is more room.

 @param [&in] lm
*>
fn void draw_beside(PopupText content, IntRect area, bool is_above, LayoutMetrics* lm) @local
{
	const GAP = 4;
	const MIN_COLS = 20;
	int left_room = area.x - 2 * GAP;
	int right_room = lm.screen_w - area.x - area.width - 2 * GAP;
	int cols = (max(left_room, right_room) - 2 * INFO_PADDING) / lm.char_width;
	if (cols < MIN_COLS) return;

	InfoBox box = wrap_info(content, min(cols, 80), lm);
	int x = right_room >= min(box.width, left_room) ? area.x + area.width + GAP : area.x - GAP - box.width;
	int y = is_above ? area.y + area.height - box.height : min(area.y, lm.screen_h - lm.footer_height - box.height);
	box.draw(x, max(y, lm.tab_bar_height), lm);
}

fn void draw_terminal(TerminalPanel* terminal, LayoutMetrics* lm) @local
{
	IntRect area = lm.terminal_rect;
	platform::draw_rect(...area.v, config::theme.panel_bg);
	platform::draw_rect(0, area.y, area.width, 2, config::theme.accent_blue);
	font::draw_text("[BUILD & RUN OUTPUT] (Ctrl+~ to toggle | Click+Drag to Copy)", 12, area.y + 6, config::theme.accent_blue);

	platform::begin_scissor(12, area.y + lm.line_height + 4, area.width - 24, area.height - lm.line_height - 8);
	int first = terminal.get_first_visible_line(lm.terminal_rows);
	for (int line = first; line < min((int)terminal.lines.len(), first + lm.terminal_rows); line++)
	{
		int y = lm.terminal_text.y + (line - first) * lm.line_height;
		String text = terminal.lines[line];
		String selected = terminal.get_selected_part(line);
		if (selected)
		{
			int x = lm.terminal_text.x + lm.get_text_width(text[:selected.ptr - text.ptr]);
			platform::draw_rect(x, y, lm.get_text_width(selected), lm.line_height, config::theme.selection_bg);
		}

		Color color = config::theme.text;
		switch
		{
			case text.contains("Error") || text.contains("error"):     color = config::theme.accent_red;
			case text.contains("Warning") || text.contains("warning"): color = config::theme.accent_yellow;
		}
		font::draw_text(text, lm.terminal_text.x, y, color);
	}
	platform::end_scissor();
}

fn void draw_footer(Editor* ed, LineCol cursor, LayoutMetrics* lm) @local
{
	const MARGIN = 12;
	Document* doc = ed.active_doc();
	int top = lm.screen_h - lm.footer_height;
	int text_y = top + (lm.footer_height - lm.char_height) / 2;
	platform::draw_rect(0, top, lm.screen_w, lm.footer_height, config::theme.footer_bg);
	font::draw_text(ed.get_file_label(), MARGIN, text_y, config::theme.text_bright);

	int middle_x = lm.screen_w / 2 - 120;
	if (doc.cursors.len() > 1)
	{
		String carets = string::tformat("[%d CARETS]", doc.cursors.len());
		font::draw_text(carets, middle_x, text_y, config::theme.accent_blue);
		middle_x += lm.get_text_width(carets) + 2 * lm.char_width;
	}
	Cursor* primary = doc.primary_cursor();
	if (primary.has_selection())
	{
		sz selected = conv::utf8_codepoints(doc.table.get_slice(primary.sel_start(), primary.sel_end()));
		font::draw_text(string::tformat("SEL: %d", selected), middle_x, text_y, config::theme.accent_yellow);
	}

	String position = string::tformat(
		"TAB %d/%d  LN: %d  COL: %d   LINES: %d  BYTES: %d",
		ed.active_tab_index + 1,
		ed.tabs.len(),
		cursor.line + 1,
		cursor.col + 1,
		doc.get_total_lines(),
		doc.table.len()
	);
	font::draw_text(position, lm.screen_w - lm.get_text_width(position) - MARGIN, text_y, config::theme.header_muted);
}

fn void render(Editor* ed, LayoutMetrics* lm)
{
	Tab* tab = ed.active_tab();
	Document* doc = &tab.doc;
	LineCol cursor = doc.get_line_col(doc.primary_cursor().pos);
	int start_line = tab.scroll_line;
	int end_line = min(doc.get_total_lines(), start_line + lm.visible_lines);

	platform::begin_frame();
	platform::clear_background(config::theme.bg);
	draw_tab_bar(ed, lm);
	draw_gutter(tab, start_line, end_line, cursor.line, lm);

	platform::begin_scissor(lm.text_start_x, lm.text_start_y, lm.editor_w, lm.editor_h - 12);
	foreach (&cur : doc.cursors)
	{
		platform::draw_rect(lm.text_start_x - 8, tab.get_y(doc.get_line(cur.pos), lm), lm.editor_w + 8, lm.line_height, config::theme.line_highlight);
	}
	if (config::settings.show_indent_guides) draw_scope_guides(tab, start_line, end_line, cursor.line, lm);
	draw_code(ed, tab, start_line, end_line, lm);
	draw_diagnostics(ed, tab, start_line, end_line, lm);
	if (ed.cursor_visible && ed.modal.kind == NONE)
	{
		foreach (&cur : doc.cursors)
		{
			LineCol place = doc.get_line_col(cur.pos);
			platform::draw_rect(tab.get_x(place.col, lm), tab.get_y(place.line, lm), 2, lm.line_height, config::theme.cursor);
		}
	}
	platform::end_scissor();

	if (lm.minimap_rect.width) draw_minimap(ed, tab, lm);
	if (doc.get_total_lines() > lm.visible_lines) draw_scrollbar(ed, tab, lm);

	int cursor_x = tab.get_x(cursor.col, lm);
	int cursor_y = tab.get_y(cursor.line, lm);
	if (ed.signature.is_active)
	{
		TokenType[] tokens = mem::talloc_array(TokenType, ed.signature.label.len);
		syntax::get_types(ed.signature.label, tokens);
		draw_info({ ed.signature.label, tokens }, cursor_x, cursor_y, lm, ed.signature.parameter);
	}
	if (ed.autocomplete.is_active) draw_suggestions(&ed.autocomplete, cursor_x, cursor_y, lm);
	if (ed.hover.info.text)
	{
		LineCol word = doc.get_line_col(ed.hover.word_start);
		draw_info(ed.hover.info, tab.get_x(word.col, lm), tab.get_y(word.line, lm), lm);
	}
	if (ed.terminal.is_open) draw_terminal(&ed.terminal, lm);
	if (ed.modal.kind != NONE) draw_modal(ed, lm);
	draw_footer(ed, cursor, lm);
	platform::end_frame();
}
