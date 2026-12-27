module c3ed;
import std;

const sz MAX_PLACES = 50;
const int NEAR_LINES = 10;

<* Where the cursor was. *>
struct Place
{
	String filepath;
	int line;
	<* In bytes from the start of the line. *>
	sz offset;
}

struct PlaceHistory
{
	List{Place} places;
	sz index;
	<* If a command took the cursor where it is, which is a new place even if it is near. *>
	bool has_jumped;
}

fn void PlaceHistory.free(&self)
{
	foreach (&place : self.places) place.filepath.free(mem);
	self.places.free();
}

fn void PlaceHistory.remove_at(&self, sz index)
{
	self.places[index].filepath.free(mem);
	self.places.remove_at(index);
}

<*
 Follows the cursor. A move of a few lines stays in the same place, any other one starts a new one.

 @param [&inout] doc
*>
fn void PlaceHistory.record(&self, Document* doc)
{
	BytePos pos = doc.primary_cursor().pos;
	int line = doc.get_line(pos);
	sz offset = pos - doc.get_line_start_of_line(line);
	bool has_jumped = self.has_jumped;
	self.has_jumped = false;
	if (self.places.len())
	{
		Place* current = &self.places[self.index];
		int distance = math::abs(line - current.line);
		if (current.filepath == doc.filepath && distance < (has_jumped ? 1 : NEAR_LINES))
		{
			current.line = line;
			current.offset = offset;
			return;
		}
		while (self.places.len() > self.index + 1) self.remove_at(self.index + 1);
		if (self.places.len() == MAX_PLACES) self.remove_at(0);
	}
	self.places.push({ doc.filepath.copy(mem), line, offset });
	self.index = self.places.len() - 1;
}

<* Goes to the tab of `path` or opens it. *>
fn bool show_file(Editor* editor, String path)
{
	foreach (int idx, &tab : editor.tabs)
	{
		if (tab.doc.filepath != path) continue;
		editor.activate_tab(idx);
		return true;
	}
	return file::exists(path) && open_file(editor, path);
}

<* Goes to the next place, or the previous one if `step` is -1. Places that are gone are forgotten. *>
fn void go_to_place(Editor* editor, int step, LayoutMetrics* lm)
{
	PlaceHistory* history = &editor.history;
	while (true)
	{
		sz target = history.index + step;
		if (target < 0 || target >= history.places.len()) return;
		if (show_file(editor, history.places[target].filepath))
		{
			history.index = target;
			break;
		}
		history.remove_at(target);
		if (step < 0) history.index--;
	}
	Place* place = &history.places[history.index];
	Tab* tab = editor.active_tab();
	place.line = min(place.line, tab.doc.get_total_lines() - 1);
	tab.goto_pos(min(tab.doc.get_line_start_of_line(place.line) + place.offset, tab.doc.get_line_end_of_line(place.line)), lm);
}
