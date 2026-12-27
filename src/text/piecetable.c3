module c3ed;
import std;

enum BufferSource : char
{
	ORIGINAL,
	ADD
}

struct Piece
{
	BufferSource source;
	BytePos offset;
	BytePos length;
}

struct PieceMutation
{
	sz piece_index;
	List{Piece} old_pieces;
	List{Piece} new_pieces;
}

struct UndoTransaction
{
	List{PieceMutation} mutations;
	List{Cursor} cursors_before;
	List{Cursor} cursors_after;
}

struct PieceTable
{
	char[] original_buffer;

	char* add_buffer;
	BytePos add_capacity;
	BytePos add_len;

	List{Piece} pieces;
	Allocator allocator;

	List{UndoTransaction*} undo_stack;
	List{UndoTransaction*} redo_stack;
	UndoTransaction* active_transaction;

	BytePos total_length;
}

const BytePos DEFAULT_ADD_CAPACITY = 4096;

<* Takes ownership of `initial_text`, which must come from `allocator`. *>
fn void PieceTable.init(&self, Allocator allocator, char[] initial_text = {})
{
	*self = {
		.allocator = allocator,
		.original_buffer = initial_text,
		.add_capacity = DEFAULT_ADD_CAPACITY,
		.add_buffer = alloc::alloc_array(allocator, char, DEFAULT_ADD_CAPACITY),
		.total_length = initial_text.len
	};
	self.pieces.init(allocator, 16);
	self.undo_stack.init(allocator, 32);
	self.redo_stack.init(allocator, 32);
	if (initial_text) self.pieces.push({ .source = ORIGINAL, .length = initial_text.len });
}

fn void PieceTable.free(&self)
{
	alloc::free(self.allocator, self.add_buffer);
	alloc::free(self.allocator, self.original_buffer.ptr);
	self.pieces.free();
	self.clear_history(&self.undo_stack);
	self.clear_history(&self.redo_stack);
	self.undo_stack.free();
	self.redo_stack.free();
	*self = {};
}

fn void PieceTable.free_transaction(&self, UndoTransaction* transaction)
{
	foreach (&mutation : transaction.mutations)
	{
		mutation.old_pieces.free();
		mutation.new_pieces.free();
	}
	transaction.mutations.free();
	transaction.cursors_before.free();
	transaction.cursors_after.free();
	alloc::free(self.allocator, transaction);
}

fn void PieceTable.clear_history(&self, List{UndoTransaction*}* stack)
{
	while (try transaction = stack.pop()) self.free_transaction(transaction);
}

<*
 Starts a change that is undone as a whole.

 @require !self.active_transaction
*>
fn void PieceTable.begin_transaction(&self, List{Cursor}* cursors)
{
	UndoTransaction* transaction = alloc::new(self.allocator, UndoTransaction);
	transaction.mutations.init(self.allocator, 8);
	transaction.cursors_before.init(self.allocator, cursors.len());
	transaction.cursors_after.init(self.allocator, cursors.len());
	transaction.cursors_before.add_all(cursors);
	self.active_transaction = transaction;
}

<*
 @param joins : "Undo it together with the one before, which must exist"
 @require self.active_transaction != null
 @return "True if the transaction changed the text"
*>
fn bool PieceTable.end_transaction(&self, List{Cursor}* cursors, bool joins = false)
{
	UndoTransaction* transaction = self.active_transaction;
	self.active_transaction = null;
	if (!transaction.mutations.len())
	{
		self.free_transaction(transaction);
		return false;
	}
	self.clear_history(&self.redo_stack);
	if (joins)
	{
		UndoTransaction* previous = self.undo_stack[^1];
		previous.mutations.add_all(&transaction.mutations);
		transaction.mutations.clear();
		self.free_transaction(transaction);
		transaction = previous;
		transaction.cursors_after.clear();
	}
	else
	{
		self.undo_stack.push(transaction);
	}
	transaction.cursors_after.add_all(cursors);
	return true;
}

fn BytePos PieceTable.len(&self) @inline => self.total_length;

<* The byte at `index`, or 0 past the end. *>
fn char PieceTable.char_at(&self, BytePos index)
{
	foreach (&piece : self.pieces)
	{
		if (index < piece.length) return self.get_bytes(piece)[index];
		index -= piece.length;
	}
	return 0;
}

fn char[] PieceTable.get_bytes(&self, Piece* piece) @inline
{
	char* buffer = piece.source == ORIGINAL ? self.original_buffer.ptr : self.add_buffer;
	return buffer[piece.offset:piece.length];
}

fn bool is_same_text(String text, String other, bool case_sensitive)
{
	if (case_sensitive) return text == other;
	return text.len == other.len && text.compare_to_ignore_case(other) == 0;
}

<* Where `needle` starts in `text`, at or after `start`. *>
fn sz? find_text(String text, String needle, bool case_sensitive, sz start = 0)
{
	if (!needle) return NOT_FOUND~;
	char lower = case_sensitive ? needle[0] : needle[0].to_lower();
	char upper = case_sensitive ? needle[0] : needle[0].to_upper();
	for (sz pos = start; pos <= text.len - needle.len; pos++)
	{
		if (text[pos] != lower && text[pos] != upper) continue;
		if (is_same_text(text[pos:needle.len], needle, case_sensitive)) return pos;
	}
	return NOT_FOUND~;
}

fn BytePos? PieceTable.find_forward(&self, BytePos start, String needle, bool case_sensitive)
{
	return start + find_text(self.get_slice(start, self.len()), needle, case_sensitive);
}

<* The last match that starts at or before `last_start`. *>
fn BytePos? PieceTable.find_backward(&self, BytePos last_start, String needle, bool case_sensitive)
{
	if (!needle) return NOT_FOUND~;
	String text = self.get_slice(0, last_start + needle.len);
	for (BytePos pos = text.len - needle.len; pos >= 0; pos--)
	{
		if (is_same_text(text[pos:needle.len], needle, case_sensitive)) return pos;
	}
	return NOT_FOUND~;
}

<* Every match that starts from `start` to `end`, without overlaps, in the temp allocator. *>
fn BytePos[] PieceTable.find_all(&self, String needle, bool case_sensitive, BytePos start = 0, BytePos end = BytePos::max)
{
	List{BytePos} matches;
	matches.tinit();
	String text = self.get_slice(start, min(end, self.len()) + needle.len - 1);
	sz pos = 0;
	while (try found = find_text(text, needle, case_sensitive, pos))
	{
		matches.push(start + found);
		pos = found + needle.len;
	}
	return matches.array_view();
}

<* Copies `text` to the add buffer and returns the piece that holds it. *>
fn Piece PieceTable.add_piece(&self, String text)
{
	BytePos offset = self.add_len;
	self.add_len += text.len;
	if (self.add_len > self.add_capacity)
	{
		self.add_capacity = max(self.add_capacity * 2, self.add_len);
		self.add_buffer = alloc::realloc(self.allocator, self.add_buffer, self.add_capacity);
	}
	self.add_buffer[offset:text.len] = text[..];
	return { .source = ADD, .offset = offset, .length = text.len };
}

<* Replaces `removed` elements at `index` with the elements of `items`. *>
macro void list_splice(list, sz index, sz removed, items)
{
	sz old_len = list.len();
	sz new_len = old_len - removed + items.len;
	sz tail = old_len - index - removed;
	if (new_len > old_len) list.resize(new_len);
	if (tail > 0)
	{
		mem::move(&list.entries[index + items.len], &list.entries[index + removed], tail * $Typeof(items[0])::size);
	}
	list.array_view()[index:items.len] = items[..];
	if (new_len < old_len) list.resize(new_len);
}

<*
 Replaces the text from `start` to `end`. `text` must not be a slice of the table.

 @require self.active_transaction != null
 @require start >= 0 && start <= end && end <= self.len()
*>
fn void PieceTable.replace_range(&self, BytePos start, BytePos end, String text)
{
	sz first = 0;
	BytePos first_start = 0;
	while (first < self.pieces.len() && first_start + self.pieces[first].length <= start)
	{
		first_start += self.pieces[first].length;
		first++;
	}

	PieceMutation mutation = { .piece_index = first };
	mutation.old_pieces.init(self.allocator, 1);
	mutation.new_pieces.init(self.allocator, 3);
	BytePos old_end = first_start;
	while (old_end < end)
	{
		Piece old = self.pieces[first + mutation.old_pieces.len()];
		mutation.old_pieces.push(old);
		old_end += old.length;
	}

	if (start > first_start)
	{
		Piece head = mutation.old_pieces[0];
		head.length = start - first_start;
		mutation.new_pieces.push(head);
	}
	if (text) mutation.new_pieces.push(self.add_piece(text));
	if (end < old_end)
	{
		Piece tail = mutation.old_pieces[^1];
		tail.offset += tail.length - (old_end - end);
		tail.length = old_end - end;
		mutation.new_pieces.push(tail);
	}

	list_splice(&self.pieces, first, mutation.old_pieces.len(), mutation.new_pieces.array_view());
	self.active_transaction.mutations.push(mutation);
	self.total_length += text.len - (end - start);
}

<*
 Undoes the last change, or redoes the last undone one, and puts the cursors of that moment in `cursors`.

 @return "False if there was nothing to do"
*>
fn bool PieceTable.step_history(&self, List{Cursor}* cursors, bool is_undo)
{
	List{UndoTransaction*}* from = is_undo ? &self.undo_stack : &self.redo_stack;
	List{UndoTransaction*}* to = is_undo ? &self.redo_stack : &self.undo_stack;
	UndoTransaction*? transaction = from.pop();
	if (catch transaction) return false;

	if (is_undo)
	{
		foreach_r (&mutation : transaction.mutations)
		{
			list_splice(&self.pieces, mutation.piece_index, mutation.new_pieces.len(), mutation.old_pieces.array_view());
		}
	}
	else
	{
		foreach (&mutation : transaction.mutations)
		{
			list_splice(&self.pieces, mutation.piece_index, mutation.old_pieces.len(), mutation.new_pieces.array_view());
		}
	}
	self.total_length = 0;
	foreach (&piece : self.pieces) self.total_length += piece.length;

	cursors.clear();
	cursors.add_all(is_undo ? &transaction.cursors_before : &transaction.cursors_after);
	to.push(transaction);
	return true;
}

<* The text from `start` to `end`, valid until the table changes or the temp allocator is reset. *>
fn String PieceTable.get_slice(&self, BytePos start, BytePos end)
{
	end = min(end, self.total_length);
	if (start >= end) return "";
	DString text;
	BytePos piece_start = 0;
	foreach (&piece : self.pieces)
	{
		BytePos piece_end = piece_start + piece.length;
		if (piece_end > start)
		{
			String part = (String)self.get_bytes(piece)[max(start - piece_start, 0)..min(end, piece_end) - piece_start - 1];
			if (part.len == end - start) return part;
			if (!text.len()) text.tinit(end - start);
			text.append(part);
			if (piece_end >= end) break;
		}
		piece_start = piece_end;
	}
	return text.str_view();
}

<* The whole text, as `get_slice` returns it. *>
fn String PieceTable.get_text(&self) => self.get_slice(0, self.total_length);
