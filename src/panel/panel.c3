module c3ed;
import std, lsp;

<* What the panel at the bottom shows. *>
enum PanelView : (String title)
{
	OUTPUT { "OUTPUT" },
	PROBLEMS { "PROBLEMS" },
	REFERENCES { "REFERENCES" }
}

const String PANEL_BUTTON_OPEN = "▲ PANEL";
const String PANEL_BUTTON_CLOSE = "▼ PANEL";

fn void toggle_panel(TerminalPanel* panel, PanelView view)
{
	panel.is_open = !panel.is_open || panel.view != view;
	panel.view = view;
}

<*
 Asks for the errors of the compiler, which the server looks for when a file is saved.

 @param [&inout] editor
*>
fn void request_problems(Editor* editor)
{
	Document* doc = editor.active_doc();
	if (!doc.is_modified) send_did_save(&editor.lsp, doc);
}

<* The list that `view` shows, or null. *>
fn PanelList* Editor.get_list(&self, PanelView view)
{
	switch (view)
	{
		case OUTPUT:     return null;
		case PROBLEMS:   return &self.workspace.diagnostics;
		case REFERENCES: return &self.references;
	}
}

fn String Editor.get_panel_title(&self, PanelView view)
{
	PanelList* list = self.get_list(view);
	return list ? string::tformat("%s (%d)", view.title, list.listed) : view.title;
}

fn IntRect Editor.get_panel_tab(&self, PanelView view, LayoutMetrics* lm)
{
	const GAP = 2;
	int left = lm.terminal_text.x;
	foreach (other : PanelView::values)
	{
		if (other == view) break;
		left += lm.get_text_width(self.get_panel_title(other)) + GAP * lm.char_width;
	}
	int top = lm.terminal_rect.y;
	return { left, top, lm.get_text_width(self.get_panel_title(view)), lm.terminal_text.y - top };
}

fn void click_panel(Editor* editor, GfxPoint mouse, LayoutMetrics* lm)
{
	TerminalPanel* panel = &editor.terminal;
	if (mouse.y < lm.terminal_text.y)
	{
		foreach (view : PanelView::values)
		{
			if (!editor.get_panel_tab(view, lm).contains_point(mouse)) continue;
			panel.view = view;
			switch (view)
			{
				case OUTPUT:     break;
				case PROBLEMS:   request_problems(editor);
				case REFERENCES: find_references(editor);
			}
		}
		return;
	}
	if (editor.get_panel_total() > lm.terminal_rows && mouse.x >= lm.panel_scrollbar_rect.x - 4)
	{
		editor.panel_scrollbar_dragging = true;
		editor.grab_thumb(editor.get_panel_thumb(lm), mouse.y);
		drag_mouse(editor, mouse, lm);
		return;
	}
	PanelList* list = editor.get_list(panel.view);
	if (!list)
	{
		panel.selecting = true;
		panel.sel_start = panel.get_line_col(mouse, lm);
		panel.sel_end = panel.sel_start;
		return;
	}
	int index = list.get_first_row(lm.terminal_rows) + (mouse.y - lm.terminal_text.y) / lm.line_height;
	if (index < list.listed) open_item(editor, list, index, lm);
}

<* How many rows the shown list has, with those out of sight. *>
fn int Editor.get_panel_total(&self)
{
	PanelList* list = self.get_list(self.terminal.view);
	return list ? list.listed : (int)self.terminal.lines.len();
}

fn int Editor.get_first_panel_row(&self, LayoutMetrics* lm)
{
	PanelList* list = self.get_list(self.terminal.view);
	return list ? list.get_first_row(lm.terminal_rows) : self.terminal.get_first_visible_line(lm.terminal_rows);
}

fn IntRect Editor.get_panel_thumb(&self, LayoutMetrics* lm)
{
	return get_scroll_thumb(lm.panel_scrollbar_rect, self.get_first_panel_row(lm), lm.terminal_rows, self.get_panel_total());
}

fn void scroll_panel_to(Editor* editor, int first_row, LayoutMetrics* lm)
{
	TerminalPanel* panel = &editor.terminal;
	int last_page = max(0, editor.get_panel_total() - lm.terminal_rows);
	first_row = math::clamp(first_row, 0, last_page);
	PanelList* list = editor.get_list(panel.view);
	if (list)
	{
		list.first_row = first_row;
		return;
	}
	panel.first_row = first_row;
	panel.follows_output = first_row == last_page;
}

<*
 Moves the thumb of the scrollbar to `y`.

 @param [&inout] editor
 @param [&in] lm
*>
fn void drag_panel_scrollbar(Editor* editor, int y, LayoutMetrics* lm)
{
	IntRect track = lm.panel_scrollbar_rect;
	int free_height = track.height - editor.get_panel_thumb(lm).height;
	scroll_panel_to(editor, get_dragged_row(y - track.y, free_height, lm.terminal_rows, editor.get_panel_total()), lm);
}

<* If `point` is on the line at the top, which resizes the panel. *>
fn bool LayoutMetrics.is_on_panel_edge(&self, GfxPoint point)
{
	const REACH = 4;
	return self.terminal_rect.height > 0 && math::abs(point.y - self.terminal_rect.y) <= REACH;
}

<* The button of the footer that opens and closes the panel. *>
fn IntRect LayoutMetrics.get_panel_button(&self)
{
	const MARGIN = 3;
	int width = self.get_text_width(PANEL_BUTTON_OPEN) + 2 * self.char_width;
	return { MARGIN, self.screen_h - self.footer_height + MARGIN, width, self.footer_height - 2 * MARGIN };
}

module c3ed::ui;
import std, c3ed, lsp @norecurse;

fn void draw_panel_tabs(Editor* ed, LayoutMetrics* lm) @local
{
	const HINT = "Ctrl+~ to toggle";
	foreach (view : PanelView::values)
	{
		IntRect box = ed.get_panel_tab(view, lm);
		bool is_active = view == ed.terminal.view;
		font::draw_text(ed.get_panel_title(view), box.x, box.y + 6, is_active ? config::theme.accent_blue : config::theme.text_muted);
		if (is_active) platform::draw_rect(box.x, box.y + box.height - 2, box.width, 2, config::theme.accent_blue);
	}
	font::draw_text(HINT, lm.screen_w - lm.get_text_width(HINT) - lm.terminal_text.x, lm.terminal_rect.y + 6, config::theme.text_muted);
}

<*
 @param [&inout] ed
 @param [&in] list
 @param [&in] lm
*>
fn void draw_list(Editor* ed, PanelList* list, LayoutMetrics* lm) @local
{
	Document* doc = ed.active_doc();
	LspPosition cursor = doc.get_lsp_position(doc.primary_cursor().pos);
	int first = list.get_first_row(lm.terminal_rows);
	for (int idx = first; idx < min(list.listed, first + lm.terminal_rows); idx++)
	{
		PanelItem* item = &list.items[idx];
		int y = lm.terminal_text.y + (idx - first) * lm.line_height;
		if (!item.get_order(doc.uri, cursor)) platform::draw_rect(0, y, lm.screen_w, lm.line_height, config::theme.line_highlight);
		font::draw_text(item.get_label(ed.workspace.root_dir), lm.terminal_text.x, y, ed.terminal.view == PROBLEMS ? get_severity_color(item.severity) : config::theme.text);
	}
}

fn void draw_output(TerminalPanel* terminal, LayoutMetrics* lm) @local
{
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
		if (try link = c3ed::find_file_link(text))
		{
			int x = lm.terminal_text.x + lm.get_text_width(text[:link.text.ptr - text.ptr]);
			platform::draw_rect(x, y + lm.line_height - 2, lm.get_text_width(link.text), 1, color);
		}
	}
}

fn void draw_bottom_panel(Editor* ed, LayoutMetrics* lm)
{
	IntRect area = lm.terminal_rect;
	platform::draw_rect(...area.v, config::theme.panel_bg);
	platform::draw_rect(0, area.y, area.width, 2, config::theme.accent_blue);
	draw_panel_tabs(ed, lm);

	platform::begin_scissor(12, area.y + lm.line_height + 4, area.width - 24, area.height - lm.line_height - 8);
	PanelList* list = ed.get_list(ed.terminal.view);
	if (list)
	{
		draw_list(ed, list, lm);
	}
	else
	{
		draw_output(&ed.terminal, lm);
	}
	platform::end_scissor();

	if (ed.get_panel_total() <= lm.terminal_rows) return;
	IntRect track = lm.panel_scrollbar_rect;
	IntRect thumb = ed.get_panel_thumb(lm);
	platform::draw_rect(...track.v, config::theme.header_bg);
	platform::draw_rect(track.x + 1, thumb.y, track.width - 2, thumb.height, ed.panel_scrollbar_dragging ? config::theme.scrollbar_act : config::theme.scrollbar);
}
