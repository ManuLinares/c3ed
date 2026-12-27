<* Completion snippets: text with placeholders that Tab goes through. *>
module c3ed;
import std;

struct SnippetStop
{
	int number;
	sz start;
	sz len;
}

<*
 The text, in the temp allocator, of a snippet as in the language server protocol, with `$1` and `${1:name}` as places to type.

 @param indent : "Added to every line after the first"
 @param [&inout] stops : "Receives the places in the order to visit them, `$0` last"
*>
fn String expand_snippet(String snippet, String indent, List{SnippetStop}* stops)
{
	DString text;
	text.tinit(snippet.len);
	SnippetStop open_stop;
	bool in_placeholder;
	sz idx = 0;
	while (idx < snippet.len)
	{
		char current = snippet[idx++];
		char next = idx < snippet.len ? snippet[idx] : 0;
		switch
		{
			case current == '\\' && next:
				text.append_char(next);
				idx++;
			case current == '$' && (next.is_digit() || next == '{'):
				in_placeholder = next == '{';
				if (in_placeholder) idx++;
				open_stop = { .start = text.len() };
				while (idx < snippet.len && snippet[idx].is_digit()) open_stop.number = open_stop.number * 10 + snippet[idx++] - '0';
				if (!in_placeholder) stops.push(open_stop);
				if (in_placeholder && idx < snippet.len && snippet[idx] == ':') idx++;
			case current == '}' && in_placeholder:
				in_placeholder = false;
				open_stop.len = text.len() - open_stop.start;
				stops.push(open_stop);
			default:
				text.append_char(current);
				if (current == '\n') text.append(indent);
		}
	}
	sort::insertionsort(stops, fn int (SnippetStop a, SnippetStop b) => (a.number ?: int::max) - (b.number ?: int::max));
	return text.str_view();
}

struct PendingStop
{
	<* Counted from the end of the document, so typing in an earlier stop does not move it. *>
	sz distance_to_end;
	sz len;
}

<* The places of an inserted snippet still to visit. The next one is last. *>
struct SnippetSession
{
	List{PendingStop} stops;
	BytePos start;
	int tab_index;
}

<* Adds the stops of a snippet inserted at `start`, to visit before the ones that remain. *>
fn void SnippetSession.add(&self, SnippetStop[] stops, BytePos start, sz document_len, int tab_index)
{
	if (!self.stops.len()) self.start = start;
	self.tab_index = tab_index;
	foreach_r (&stop : stops)
	{
		self.stops.push({ .distance_to_end = document_len - start - stop.start, .len = stop.len });
	}
}

fn bool SnippetSession.contains(&self, BytePos pos, sz document_len)
{
	PendingStop? next = self.stops.last();
	if (catch next) return false;
	return pos >= self.start && pos + next.distance_to_end <= document_len;
}

<*
 Selects the next placeholder.

 @return "False if none is left"
*>
fn bool Editor.goto_next_stop(&self)
{
	PendingStop? stop = self.snippet.stops.pop();
	if (catch stop) return false;
	Document* doc = self.active_doc();
	BytePos start = doc.table.len() - stop.distance_to_end;
	doc.select(start, start + stop.len);
	self.reset_cursor_blink();
	return true;
}
