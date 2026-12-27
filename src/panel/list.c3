module c3ed;
import std, lsp, uri;

<* A message about a place in a file. *>
struct PanelItem
{
	String uri;
	LspRange range;
	String message;
	DiagnosticSeverity severity;
}

fn void PanelItem.free(&self)
{
	self.uri.free(mem);
	self.message.free(mem);
}

fn bool PanelItem.is_at(&self, Document* doc, BytePos pos)
{
	if (self.uri != doc.uri) return false;
	return pos >= doc.get_pos_from_lsp(self.range.start) && pos <= doc.get_pos_from_lsp(self.range.end);
}

<* Negative if the item is before a position of `uri`, 0 if it is there. *>
fn sz PanelItem.get_order(&self, String uri, LspPosition position)
{
	if (self.uri != uri) return self.uri.compare_to(uri);
	if (self.range.start.line != position.line) return self.range.start.line - position.line;
	return self.range.start.character - position.character;
}

fn bool PanelItem.is_same(&self, PanelItem* other)
{
	return !self.get_order(other.uri, other.range.start) && self.severity == other.severity && self.message == other.message;
}

struct PanelList
{
	<* By file and position, with the hints at the end. *>
	List{PanelItem} items;
	<* How many there are before the hints, which only show in the text. *>
	int listed;
	int first_row;
}

fn void PanelList.init(&self)
{
	*self = {};
	self.items.init(mem, 32);
}

fn void PanelList.free(&self)
{
	self.clear();
	self.items.free();
}

fn void PanelList.clear(&self)
{
	foreach (&item : self.items) item.free();
	self.items.clear();
	self.listed = 0;
}

fn void PanelList.add(&self, String uri, LspRange range, String message, DiagnosticSeverity severity)
{
	self.items.push({ uri.copy(mem), range, message.copy(mem), severity });
}

<* Sorts the items and drops the repeated ones. *>
fn void PanelList.sort(&self)
{
	sort::quicksort(&self.items, fn int (PanelItem a, PanelItem b)
	{
		if ((a.severity == HINT) != (b.severity == HINT)) return a.severity == HINT ? 1 : -1;
		sz order = a.get_order(b.uri, b.range.start);
		if (order) return order < 0 ? -1 : 1;
		if (a.severity != b.severity) return a.severity < b.severity ? -1 : 1;
		return a.message.compare_to(b.message);
	});
	foreach_r (idx, &item : self.items)
	{
		if (!idx || !item.is_same(&self.items[idx - 1])) continue;
		item.free();
		self.items.remove_at(idx);
	}
	self.listed = 0;
	foreach (&item : self.items)
	{
		if (item.severity != HINT) self.listed++;
	}
}

<* Replaces the diagnostics of one file. The compiler repeats those of generic code for every type it is used with. *>
fn void PanelList.set_diagnostics(&self, String uri, LspDiagnostic[] diagnostics)
{
	foreach_r (idx, &old : self.items)
	{
		if (old.uri != uri) continue;
		old.free();
		self.items.remove_at(idx);
	}
	foreach (&diagnostic : diagnostics) self.add(uri, diagnostic.range, diagnostic.message, diagnostic.severity);
	self.sort();
}

<* The first item on screen, when `rows` fit. *>
fn int PanelList.get_first_row(&self, int rows) => math::clamp(self.first_row, 0, max(0, self.listed - rows));

<* The item in one line, with its path from `root_dir`. *>
fn String PanelItem.get_label(&self, String root_dir)
{
	String path = uri::parse(tmem, self.uri).path ?? self.uri;
	String root = string::tformat("%s/", uri::from_file_path(tmem, root_dir).path);
	if (path.starts_with(root)) path = path[root.len..];
	Splitter lines = self.message.tokenize("\n");
	return string::tformat("%s:%d:%d: %s", path, self.range.start.line + 1, self.range.start.character + 1, lines.next() ?? "");
}

fn void open_item(Editor* editor, PanelList* list, int index, LayoutMetrics* lm)
{
	list.first_row = math::clamp(list.get_first_row(lm.terminal_rows), index - lm.terminal_rows + 1, index);
	PanelItem* item = &list.items[index];
	goto_location(editor, { item.uri, item.range }, lm);
}

<*
 Opens the next item after the cursor, or the previous one if `step` is -1, going around the end.

 @param [&inout] list
*>
fn void step_item(Editor* editor, PanelList* list, int step, LayoutMetrics* lm)
{
	int count = list.listed;
	if (!count)
	{
		editor.show_status("NOTHING TO GO TO");
		return;
	}
	Document* doc = editor.active_doc();
	LspPosition position = doc.get_lsp_position(doc.primary_cursor().pos);
	int index = step > 0 ? 0 : count - 1;
	while (index >= 0 && index < count && list.items[index].get_order(doc.uri, position) * step <= 0) index += step;
	open_item(editor, list, (index + count) % count, lm);
}
