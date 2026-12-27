module c3ed;
import std, lsp, analyzer;

alias BytePos = sz;

struct LineCol
{
	int line;
	int col;
}

struct TextRange
{
	BytePos start;
	BytePos end;
}

struct Cursor
{
	BytePos pos;
	BytePos anchor;
	<* The column that moving up and down aims for. *>
	int target_col;
}

fn bool Cursor.has_selection(&self) @inline => self.pos != self.anchor;
fn BytePos Cursor.sel_start(&self) @inline => min(self.pos, self.anchor);
fn BytePos Cursor.sel_end(&self) @inline => max(self.pos, self.anchor);

<* Goes to `pos` without selecting. *>
fn void Cursor.move_to(&self, BytePos pos)
{
	self.pos = pos;
	self.anchor = pos;
}

fn int compare_cursors(Cursor left, Cursor right)
{
	switch
	{
		case left.pos < right.pos:       return -1;
		case left.pos > right.pos:       return 1;
		case left.anchor < right.anchor: return -1;
		case left.anchor > right.anchor: return 1;
		default:                         return 0;
	}
}

fn bool is_word_char(char c) => c.is_alnum() || c == '_' || c >= 0x80;
<*
 The first word of `text` at or after `*pos`, which moves past it.

 @param [&inout] pos
*>
fn String? next_word(String text, sz* pos)
{
	sz start = *pos;
	while (start < text.len && !is_word_char(text[start])) start++;
	if (start == text.len) return NOT_FOUND~;
	sz end = start;
	while (end < text.len && is_word_char(text[end])) end++;
	*pos = end;
	return text[start:end - start];
}

<* Where a cursor at `pos` goes. *>
alias CursorMove = fn BytePos(PieceTable* table, BytePos pos);

fn BytePos get_prev_char_pos(PieceTable* table, BytePos pos)
{
	if (pos == 0) return 0;
	pos--;
	while (pos > 0 && conv::is_cont(table.char_at(pos))) pos--;
	return pos;
}

fn BytePos get_next_char_pos(PieceTable* table, BytePos pos)
{
	if (pos >= table.len()) return table.len();
	pos++;
	while (conv::is_cont(table.char_at(pos))) pos++;
	return pos;
}

<* Where the word around or before `pos` starts, or `pos` if there is none. *>
fn BytePos get_word_start(PieceTable* table, BytePos pos)
{
	while (pos > 0 && is_word_char(table.char_at(pos - 1))) pos--;
	return pos;
}

fn BytePos get_prev_word_pos(PieceTable* table, BytePos pos)
{
	while (pos > 0 && !is_word_char(table.char_at(pos - 1))) pos--;
	return get_word_start(table, pos);
}

fn BytePos get_next_word_pos(PieceTable* table, BytePos pos)
{
	while (pos < table.len() && !is_word_char(table.char_at(pos))) pos++;
	while (is_word_char(table.char_at(pos))) pos++;
	return pos;
}

enum CharKind
{
	SPACE,
	SYMBOL,
	WORD
}

fn CharKind get_char_kind(char c)
{
	if (is_word_char(c)) return WORD;
	return c.is_space() ? SPACE : SYMBOL;
}

<*
 The word or the run of symbols at `pos`, or the word that ends there. Empty at white space.

 @param [&in] table
*>
fn TextRange get_word_bounds(PieceTable* table, BytePos pos)
{
	bool is_at_end = pos == table.len();
	bool is_after_word = pos > 0 && !is_word_char(table.char_at(pos)) && is_word_char(table.char_at(pos - 1));
	if (is_after_word || (is_at_end && pos > 0)) pos--;
	CharKind kind = get_char_kind(table.char_at(pos));
	if (pos == table.len() || kind == SPACE) return { pos, pos };

	BytePos start = pos;
	while (start > 0 && get_char_kind(table.char_at(start - 1)) == kind) start--;
	BytePos end = pos + 1;
	while (end < table.len() && get_char_kind(table.char_at(end)) == kind) end++;
	return { start, end };
}

<* What an edit does, which decides if it is undone with the one before. *>
enum EditKind
{
	OTHER,
	TYPE,
	<* An Enter or a pair of brackets, which typing goes on from. *>
	TYPE_START,
	FIRST_SPACE,
	MORE_SPACES,
	DELETE_LEFT,
	DELETE_RIGHT
}

<* If `next` is undone together with `last`. A word goes with the space before it. *>
fn bool joins_edit(EditKind last, EditKind next)
{
	switch (next)
	{
		case TYPE:         return last == TYPE || last == TYPE_START || last == FIRST_SPACE;
		case MORE_SPACES:
		case DELETE_LEFT:
		case DELETE_RIGHT: return last == next || (next == MORE_SPACES && last == FIRST_SPACE);
		default:           return false;
	}
}

struct Document
{
	String filepath;
	bool is_file_specified;
	bool is_modified;
	Time last_disk_mtime;
	<* The copy of the unsaved text, if there is one. *>
	String backup_path;
	<* When to write the next copy, or 0 if nothing has changed since the last one. *>
	double backup_due;

	PieceTable table;
	<* Never empty. *>
	List{BytePos} line_starts;
	<* In text order. *>
	List{LongToken} long_tokens;
	<* Never empty. *>
	List{Cursor} cursors;
	EditKind last_edit;
	GitDiffStore git;

	<* The name the language server knows it by, or empty. *>
	String uri;
	int version;
	List{PendingEdit} pending_edits;
	bool needs_full_sync;
	<* The request to format it and the version it was for. *>
	int format_id;
	int format_version;
}

<* Takes ownership of `content`, which must come from `mem`. *>
fn void Document.init(&self, String filepath, bool file_specified = false, char[] content = {})
{
	*self = { .filepath = filepath.copy(mem), .is_file_specified = file_specified };
	self.table.init(mem, content);
	self.line_starts.init(mem, 32);
	self.long_tokens.init(mem);
	self.cursors.init(mem, 8);
	self.cursors.push({});
	self.git.init();
	self.pending_edits.init(mem, 0);
	self.rebuild_line_index();
}

<*
 Replaces the text with the content of the file. If it cannot be read, the text stays.

 @param [&inout] doc
*>
fn void? reload_document(Document* doc)
{
	char[] content = file::load(mem, doc.filepath)!;
	doc.table.free();
	doc.table.init(mem, content);
	doc.rebuild_line_index();
	doc.is_modified = false;
	update_git_marks(&doc.git, doc.filepath);
}

fn void Document.free(&self)
{
	self.table.free();
	self.line_starts.free();
	self.long_tokens.free();
	self.cursors.free();
	self.git.hunks.free();
	self.forget_server();
	self.pending_edits.free();
	self.filepath.free(mem);
	self.backup_path.free(mem);
	*self = {};
}

fn Cursor* Document.primary_cursor(&self) => &self.cursors[0];

fn void Document.select(&self, BytePos anchor, BytePos pos)
{
	*self.primary_cursor() = { .pos = pos, .anchor = anchor, .target_col = self.get_col(pos) };
}

<* Leaves only the primary cursor. *>
fn void Document.drop_other_cursors(&self) => self.cursors.resize(1);

<* Leaves a single cursor at `pos`. *>
fn void Document.set_cursor(&self, BytePos pos)
{
	self.drop_other_cursors();
	self.select(pos, pos);
}

fn bool Document.has_selection(&self)
{
	foreach (&cur : self.cursors)
	{
		if (cur.has_selection()) return true;
	}
	return false;
}

<* If a selection touches the text from `start` to `end`. *>
fn bool Document.is_selected(&self, BytePos start, BytePos end)
{
	foreach (&cur : self.cursors)
	{
		if (cur.has_selection() && start < cur.sel_end() && end > cur.sel_start()) return true;
	}
	return false;
}

<* Copies the selections to the clipboard, one per line. *>
fn void copy_selection(Document* doc)
{
	DString text;
	text.tinit();
	foreach (&cur : doc.cursors)
	{
		if (!cur.has_selection()) continue;
		if (text.len()) text.append_char('\n');
		text.append(doc.table.get_slice(cur.sel_start(), cur.sel_end()));
	}
	if (text.len()) platform::set_clipboard(text.str_view());
}

fn int Document.get_total_lines(&self) => (int)self.line_starts.len();

fn BytePos Document.get_line_start_of_line(&self, int line)
{
	if (line <= 0) return 0;
	return line < self.get_total_lines() ? self.line_starts[line] : self.table.len();
}

<* Where the line break of `line` is, or the end of the text. *>
fn BytePos Document.get_line_end_of_line(&self, int line)
{
	int next = line + 1;
	return next < self.get_total_lines() ? self.line_starts[next] - 1 : self.table.len();
}

fn BytePos Document.get_line_start(&self, BytePos pos) => self.line_starts[self.get_line(pos)];
fn BytePos Document.get_line_end(&self, BytePos pos) => self.get_line_end_of_line(self.get_line(pos));

fn String Document.get_line_text(&self, int line)
{
	return self.table.get_slice(self.get_line_start_of_line(line), self.get_line_end_of_line(line));
}

fn int Document.get_line(&self, BytePos pos)
{
	sz low = 0;
	sz high = self.line_starts.len() - 1;
	while (low < high)
	{
		sz middle = (low + high + 1) / 2;
		if (self.line_starts[middle] <= pos)
		{
			low = middle;
		}
		else
		{
			high = middle - 1;
		}
	}
	return (int)low;
}

<* The column after a character that starts with `first` at `col`. *>
fn int get_next_col(int col, char first) @inline
{
	switch
	{
		case first == '\t':
			return col + config::settings.tab_size - col % config::settings.tab_size;
		case first == '\r':
		case conv::is_cont(first):
			return col;
		default:
			return col + 1;
	}
}

fn int Document.get_col(&self, BytePos pos)
{
	int col = 0;
	foreach (c : self.table.get_slice(self.get_line_start(pos), pos)) col = get_next_col(col, c);
	return col;
}

fn LineCol Document.get_line_col(&self, BytePos pos) => { .line = self.get_line(pos), .col = self.get_col(pos) };

fn BytePos Document.get_pos_from_line_col(&self, int line, int target_col)
{
	line = max(line, 0);
	String text = self.get_line_text(line);
	int col = 0;
	sz offset = 0;
	while (offset < text.len && (col < target_col || conv::is_cont(text[offset])))
	{
		col = get_next_col(col, text[offset]);
		offset++;
	}
	return self.get_line_start_of_line(line) + offset;
}

<*
 Sorts the cursors and merges the ones that touch.

 @param keeps_columns : "Set after moving up or down, which aims for the same column again"
*>
fn void Document.normalize_cursors(&self, bool keeps_columns = false)
{
	foreach (&cur : self.cursors)
	{
		cur.pos = min(cur.pos, self.table.len());
		cur.anchor = min(cur.anchor, self.table.len());
	}
	sort::quicksort(&self.cursors, &compare_cursors);

	for (sz next = 1; next < self.cursors.len();)
	{
		Cursor* cur = &self.cursors[next - 1];
		Cursor* other = &self.cursors[next];
		if (other.sel_start() > cur.sel_end())
		{
			next++;
			continue;
		}
		BytePos end = max(cur.sel_end(), other.sel_end());
		cur.anchor = min(cur.sel_start(), other.sel_start());
		cur.pos = end;
		self.cursors.remove_at(next);
	}
	if (keeps_columns) return;
	foreach (&cur : self.cursors) cur.target_col = self.get_col(cur.pos);
}

<* Adds where the lines after each line break of `text` start. `text` is at `start` in the document. *>
fn void add_line_starts(List{BytePos}* line_starts, String text, BytePos start) @local
{
	foreach (idx, c : text)
	{
		if (c == '\n') line_starts.push(start + idx + 1);
	}
}

<* Scans the whole text again, after a change that did not go through `edit`. *>
fn void Document.rebuild_line_index(&self) => @pool()
{
	self.needs_full_sync = true;
	self.line_starts.clear();
	self.line_starts.push(0);
	String text = self.table.get_text();
	add_line_starts(&self.line_starts, text, 0);
	self.long_tokens.clear();
	self.update_long_tokens(0, 0, text.len);
	self.normalize_cursors();
}

<*
 Lexes again from the line of an edit to where the tokens are the old ones.

 @param edit_start : "The first changed byte"
 @param removed : "How many bytes were removed there"
 @param inserted : "How many bytes are there instead"
*>
fn void Document.update_long_tokens(&self, BytePos edit_start, sz removed, sz inserted)
{
	BytePos start = self.get_line_start(edit_start);
	sz first = 0;
	while (first < self.long_tokens.len() && self.long_tokens[first].end < start) first++;
	if (first < self.long_tokens.len()) start = min(start, self.long_tokens[first].start);

	BytePos edit_end = edit_start + inserted;
	sz moved_by = inserted - removed;
	sz kept = first;
	List{LongToken} found;
	found.tinit();
	for (sz window = edit_end - start + 4096; !self.scan_long_tokens(start, window, edit_end, moved_by, &kept, &found); window *= 4)
	{
		found.clear();
		kept = first;
	}

	list_splice(&self.long_tokens, first, kept - first, found.array_view());
	if (!moved_by) return;
	foreach (&token : self.long_tokens.array_view()[first + found.len()..])
	{
		token.start += moved_by;
		token.end += moved_by;
	}
}

<*
 @param kept : "Set to the first old token that stays"
 @return "False if `window` bytes were not enough"
*>
fn bool Document.scan_long_tokens(&self, BytePos start, sz window, BytePos edit_end, sz moved_by, sz* kept, List{LongToken}* found)
{
	String text = self.table.get_slice(start, start + window);
	bool is_whole = start + text.len >= self.table.len();
	CodeScanner scanner;
	scanner.init(text);
	int previous_line = 0;
	while (true)
	{
		Token token = scanner.next();
		if (scanner.is_at_end() && !is_whole) return false;
		if (token.kind == EOF)
		{
			*kept = self.long_tokens.len();
			return true;
		}
		sz offset = token.text - text.ptr;
		if (token.start.line > previous_line)
		{
			sz line_start = offset;
			while (text[line_start - 1] != '\n') line_start--;
			if (start + line_start > edit_end)
			{
				// The old tokens stay if none of them was open at the start of this line.
				BytePos old_start = start + line_start - moved_by;
				while (*kept < self.long_tokens.len() && self.long_tokens[*kept].end < old_start) (*kept)++;
				if (*kept == self.long_tokens.len() || self.long_tokens[*kept].start >= old_start) return true;
			}
		}
		previous_line = scanner.lexer.location.line;
		if (previous_line > token.start.line) found.push({ start + offset, start + offset + token.len });
	}
}

<* Sets the type of every byte from the start of a line at `start`. *>
fn void Document.get_token_types(&self, BytePos start, TokenType[] types)
{
	BytePos end = start + types.len;
	foreach (&token : self.long_tokens)
	{
		if (token.end <= start) continue;
		if (token.start >= start) break;
		sz len = min(token.end, end) - start;
		types[:len] = syntax::get_long_type(self.table.char_at(token.start));
		types = types[len..];
		start += len;
		break;
	}
	syntax::get_types(self.table.get_slice(start, end), types);
}

<* Follows a change that replaced `removed` bytes at `start` with `text`. *>
fn void Document.update_line_index(&self, BytePos start, sz removed, String text) => @pool()
{
	sz line = self.get_line(start);
	sz first = line + 1;
	sz last = first;
	while (last < self.line_starts.len() && self.line_starts[last] <= start + removed) last++;

	List{BytePos} added;
	added.tinit();
	add_line_starts(&added, text, start);
	list_splice(&self.line_starts, first, last - first, added.array_view());
	foreach (&line_start : self.line_starts.array_view()[first + added.len()..]) *line_start += text.len - removed;
	self.update_long_tokens(start, removed, text.len);
}

<* `text` instead of what is from `start` to `end`. *>
struct Replacement
{
	BytePos start;
	BytePos end;
	String text;
}

<* Where `pos` is after the replacement. *>
fn BytePos Replacement.move_pos(&self, BytePos pos)
{
	if (pos < self.start) return pos;
	return max(pos - (self.end - self.start), self.start) + self.text.len;
}

<* Makes the replacements, which are in text order, as one edit and moves the cursors with them. *>
fn void Document.replace_texts(&self, Replacement[] changes)
{
	if (!changes) return;
	BytePos start = changes[0].start;
	String old_text = self.table.get_slice(start, changes[^1].end);
	DString text;
	text.tinit(old_text.len);
	BytePos done = start;
	foreach (&change : changes)
	{
		text.append(old_text[done - start..change.start - start - 1]);
		text.append(change.text);
		done = change.end;
	}
	self.edit(start, done, text.str_view());
	foreach (&cur : self.cursors)
	{
		foreach_r (&change : changes)
		{
			cur.pos = change.move_pos(cur.pos);
			cur.anchor = change.move_pos(cur.anchor);
		}
	}
}

<* Replaces the text from `start` to `end`. Undo, the line index and the language server follow. *>
fn void Document.edit(&self, BytePos start, BytePos end, String text)
{
	if (start == end && !text) return;
	if (self.uri && !self.needs_full_sync)
	{
		LspRange range = { self.get_lsp_position(start), self.get_lsp_position(end) };
		self.pending_edits.push({ .range = range, .text = text.copy(mem) });
	}
	self.table.replace_range(start, end, text);
	self.update_line_index(start, end - start, text);
}

<* Makes the edits of the body a single step to undo. A `return` in the body would leave it open. *>
macro void Document.@transaction(&self, EditKind kind = OTHER; @body())
{
	bool joins = joins_edit(self.get_last_edit(), kind);
	self.table.begin_transaction(&self.cursors);
	@body();
	self.normalize_cursors();
	if (self.table.end_transaction(&self.cursors, joins)) self.mark_modified();
	self.last_edit = kind;
}

fn void Document.mark_modified(&self)
{
	self.is_modified = true;
	self.backup_due = platform::get_time() + config::TIMING.backup_delay;
}

<* The kind of the last edit, or `OTHER` if the cursors have moved since. *>
fn EditKind Document.get_last_edit(&self)
{
	UndoTransaction*? last = self.table.undo_stack.last();
	if (catch last) return OTHER;
	if (last.cursors_after.len() != self.cursors.len()) return OTHER;
	foreach (idx, &cur : self.cursors)
	{
		Cursor* old = &last.cursors_after[idx];
		if (cur.pos != old.pos || cur.anchor != old.anchor) return OTHER;
	}
	return self.last_edit;
}

<* Applies edits from the language server, which are in text order. The cursors stay at the same code. *>
fn void Document.apply_server_edits(&self, TextEdit[] edits)
{
	self.@transaction()
	{
		foreach_r (&change : edits)
		{
			BytePos start = self.get_pos_from_lsp(change.range.start);
			BytePos end = self.get_pos_from_lsp(change.range.end);
			String old_text = self.table.get_slice(start, end);
			foreach (&cur : self.cursors)
			{
				cur.pos = start + get_reformatted_pos(old_text, change.newText, cur.pos - start);
				cur.anchor = start + get_reformatted_pos(old_text, change.newText, cur.anchor - start);
			}
			self.edit(start, end, change.newText);
		}
	};
}

<* Where `pos` of `old_text` is in `new_text`, which differs in its white space. It may be outside of the text. *>
fn sz get_reformatted_pos(String old_text, String new_text, sz pos) @local
{
	if (pos <= 0) return pos;
	if (pos >= old_text.len) return pos + new_text.len - old_text.len;
	bool is_before_code = old_text[pos - 1].is_space();
	sz letters = is_before_code ? 1 : 0;
	foreach (letter : old_text[:pos])
	{
		if (!letter.is_space()) letters++;
	}
	foreach (idx, letter : new_text)
	{
		if (letter.is_space()) continue;
		letters--;
		if (!letters) return is_before_code ? idx : idx + 1;
	}
	return new_text.len;
}

fn void Document.clear_pending_edits(&self)
{
	foreach (&edit : self.pending_edits) edit.text.free(mem);
	self.pending_edits.clear();
	self.needs_full_sync = false;
}

fn void Document.forget_server(&self)
{
	self.clear_pending_edits();
	self.uri.free(mem);
	self.uri = {};
}

fn LspPosition Document.get_lsp_position(&self, BytePos pos)
{
	String before = self.table.get_slice(self.get_line_start(pos), pos);
	return { .line = self.get_line(pos), .character = core::utf16_units(before) };
}

fn BytePos Document.get_pos_from_lsp(&self, LspPosition position)
{
	int line = (int)position.line;
	BytePos start = self.get_line_start_of_line(line);
	String text = self.get_line_text(line);
	sz units = 0;
	foreach (idx, c : text)
	{
		if (units >= position.character && core::utf16_units_of_byte(c)) return start + idx;
		units += core::utf16_units_of_byte(c);
	}
	return start + text.len;
}

<* Runs the body for each cursor, from the last to the first. *>
macro void Document.@mutate_cursors(&self, EditKind kind = OTHER; @body(Cursor* cur))
{
	self.@transaction(kind)
	{
		sort::quicksort(&self.cursors, &compare_cursors);
		foreach_r (idx, &cur : self.cursors)
		{
			sz old_len = self.table.len();
			@body(cur);
			sz moved_by = self.table.len() - old_len;
			foreach (&later : self.cursors.array_view()[idx + 1..])
			{
				later.pos += moved_by;
				later.anchor += moved_by;
			}
		}
	};
}

<*
 Replaces the text from `start` to `end` and puts `cur` after it.

 @param [&inout] cur
*>
fn void Document.edit_at_cursor(&self, Cursor* cur, BytePos start, BytePos end, String text)
{
	self.edit(start, end, text);
	cur.move_to(start + text.len);
}

<* Makes the replacements that the body adds for each line with a cursor or selection. *>
macro void Document.@edit_selected_lines(&self; @body(BytePos line_start, BytePos line_end, List{Replacement}* changes))
{
	List{Replacement} changes;
	changes.tinit();
	foreach (line : self.get_selected_lines())
	{
		@body(self.get_line_start_of_line(line), self.get_line_end_of_line(line), &changes);
	}
	self.@transaction()
	{
		self.replace_texts(changes.array_view());
	};
}

<* The lines with a cursor or selection, in text order. *>
fn List{int} Document.get_selected_lines(&self)
{
	self.normalize_cursors();
	List{int} lines;
	lines.tinit();
	int next = 0;
	foreach (&cur : self.cursors)
	{
		int last = self.get_line(cur.sel_end());
		bool ends_before_text = cur.has_selection() && cur.sel_end() == self.line_starts[last];
		if (ends_before_text) last--;
		for (next = max(next, self.get_line(cur.sel_start())); next <= last; next++) lines.push(next);
	}
	return lines;
}

<* Puts `text` at every cursor, over the selections. *>
fn void Document.insert_text(&self, String text)
{
	self.@mutate_cursors(; cur)
	{
		self.edit_at_cursor(cur, cur.sel_start(), cur.sel_end(), text);
	};
}

<* Types a character at every cursor. An opening bracket brings its closing one, which is typed over. *>
fn void Document.insert_char(&self, String letter)
{
	const String OPENING = "([{\"'";
	const String CLOSING = ")]}\"'";
	bool is_closing = CLOSING.contains(letter);
	char closing = 0;
	if (config::settings.auto_close_brackets)
	{
		if (try idx = OPENING.index_of(letter)) closing = CLOSING[idx];
	}
	EditKind kind = closing ? TYPE_START : TYPE;
	if (letter == " ")
	{
		EditKind last = self.get_last_edit();
		kind = last == FIRST_SPACE || last == MORE_SPACES ? MORE_SPACES : FIRST_SPACE;
	}

	self.@mutate_cursors(kind; cur)
	{
		BytePos start = cur.sel_start();
		bool types_over = is_closing && !cur.has_selection() && self.table.char_at(start) == letter[0];
		if (!types_over) self.edit_at_cursor(cur, start, cur.sel_end(), closing ? string::tformat("%s%c", letter, closing) : letter);
		cur.move_to(start + letter.len);
	};
}

<* The spaces and tabs before the text of the line at `pos`, up to `pos`. *>
fn String Document.get_indent(&self, BytePos pos)
{
	String line = self.table.get_slice(self.get_line_start(pos), pos);
	return line[:line.len - line.trim_left(" \t").len];
}

fn void Document.handle_enter(&self)
{
	self.@mutate_cursors(TYPE_START; cur)
	{
		BytePos start = cur.sel_start();
		BytePos end = cur.sel_end();
		char before = start > 0 ? self.table.char_at(start - 1) : 0;
		bool is_between_braces = before == '{' && self.table.char_at(end) == '}';
		String indent = self.get_indent(start);
		String text = string::tformat("\n%s%s", indent, before == '{' || before == ':' ? "\t" : "");
		self.edit_at_cursor(cur, start, end, is_between_braces ? string::tformat("%s\n%s", text, indent) : text);
		cur.move_to(start + text.len);
	};
}

<* Deletes the selections. A cursor without one deletes up to where `move` goes. *>
fn void Document.delete_to(&self, CursorMove move, EditKind kind = OTHER)
{
	self.@mutate_cursors(kind; cur)
	{
		if (!cur.has_selection()) cur.pos = move(&self.table, cur.pos);
		self.edit_at_cursor(cur, cur.sel_start(), cur.sel_end(), "");
	};
}

fn void Document.indent_block(&self)
{
	self.@edit_selected_lines(; line_start, line_end, changes)
	{
		changes.push({ line_start, line_start, "\t" });
	};
}

fn void Document.outdent_block(&self)
{
	self.@edit_selected_lines(; line_start, line_end, changes)
	{
		String indent = self.get_indent(line_end);
		sz removed = 0;
		if (indent.starts_with("\t"))
		{
			removed = 1;
		}
		else
		{
			while (removed < min(indent.len, config::settings.tab_size) && indent[removed] == ' ') removed++;
		}
		if (removed) changes.push({ line_start, line_start + removed, "" });
	};
}

fn void Document.toggle_comment(&self)
{
	bool all_commented = true;
	foreach (line : self.get_selected_lines())
	{
		String text = self.get_line_text(line);
		if (text && !text.trim_left(" \t").starts_with("//")) all_commented = false;
	}

	self.@edit_selected_lines(; line_start, line_end, changes)
	{
		BytePos start = line_start + self.get_indent(line_end).len;
		String text = self.table.get_slice(start, line_end);
		sz removed = text.starts_with("// ") ? 3 : 2;
		switch
		{
			case !all_commented: changes.push({ start, start, "// " });
			case text.len > 0:   changes.push({ start, start + removed, "" });
		}
	};
}

fn void Document.duplicate_line(&self)
{
	List{int} lines = self.get_selected_lines();
	BytePos end = self.get_line_end_of_line(lines[^1]);
	String copy = string::tformat("\n%s", self.table.get_slice(self.get_line_start_of_line(lines[0]), end));
	self.@transaction()
	{
		self.edit(end, end, copy);
		self.shift_cursors(copy.len);
	};
}

fn void Document.shift_cursors(&self, sz distance)
{
	foreach (&cur : self.cursors)
	{
		cur.pos += distance;
		cur.anchor += distance;
	}
}

fn void Document.delete_line(&self)
{
	self.@edit_selected_lines(; line_start, line_end, changes)
	{
		bool is_next = changes.len() && (*changes)[^1].end == line_start;
		if (!is_next) changes.push({ .start = line_start });
		Replacement* deleted = &(*changes)[^1];
		deleted.end = min(line_end + 1, self.table.len());
		if (line_end == self.table.len() && deleted.start > 0)
		{
			// Without a line break after it, the one before goes.
			deleted.start--;
			if (deleted.start > 0 && self.table.char_at(deleted.start - 1) == '\r') deleted.start--;
		}
	};
}

fn void Document.move_lines_vertical(&self, bool move_up)
{
	List{int} lines = self.get_selected_lines();
	int first = lines[0];
	int last = lines[^1];
	if (move_up ? first == 0 : last == self.get_total_lines() - 1) return;

	// The selected lines and the line they swap with, in document order.
	int lower_line = move_up ? first : last + 1;
	BytePos start = self.get_line_start_of_line(move_up ? first - 1 : first);
	BytePos lower_start = self.get_line_start_of_line(lower_line);
	BytePos end = self.get_line_end_of_line(move_up ? last : lower_line);
	sz upper_len = lower_start - start;
	sz lower_len = end - lower_start + 1;
	String swapped = string::tformat("%s\n%s", self.table.get_slice(lower_start, end), self.table.get_slice(start, lower_start - 1));

	self.@transaction()
	{
		self.edit(start, end, swapped);
		self.shift_cursors(move_up ? -upper_len : lower_len);
	};
}

fn void Document.convert_case_selection(&self, bool to_upper)
{
	self.@mutate_cursors(; cur)
	{
		String text = self.table.get_slice(cur.sel_start(), cur.sel_end());
		self.edit(cur.sel_start(), cur.sel_end(), to_upper ? text.to_upper_tcopy() : text.to_lower_tcopy());
	};
}

fn void Document.jump_to_matching_bracket(&self, bool select)
{
	const String BRACKETS = "()[]{}";
	BytePos total = self.table.len();
	if (!total) return;
	Cursor* cur = self.primary_cursor();
	BytePos pos = min(cur.pos, total - 1);

	sz? found = BRACKETS.index_of_char(self.table.char_at(pos));
	if (catch found)
	{
		pos = get_prev_char_pos(&self.table, pos);
		found = BRACKETS.index_of_char(self.table.char_at(pos));
	}
	if (catch found) return;

	bool is_open = found % 2 == 0;
	char bracket = BRACKETS[found];
	char match   = BRACKETS[is_open ? found + 1 : found - 1];
	int depth    = 1;
	while (is_open || pos > 0)
	{
		pos = is_open ? get_next_char_pos(&self.table, pos) : get_prev_char_pos(&self.table, pos);
		if (pos >= total) return;
		char c = self.table.char_at(pos);
		switch
		{
			case c == bracket:
				depth++;
			case c == match:
				depth--;
				if (depth > 0) continue;
				self.select(select ? cur.anchor : pos, pos);
				return;
		}
	}
}

fn void Document.add_cursor_vertical(&self, bool above)
{
	if (self.has_selection()) return;
	sz count = self.cursors.len();
	for (sz idx = 0; idx < count; idx++)
	{
		Cursor cur = self.cursors[idx];
		int line = self.get_line(cur.pos) + (above ? -1 : 1);
		if (line < 0 || line >= self.get_total_lines()) continue;
		BytePos pos = self.get_pos_from_line_col(line, cur.target_col);
		self.cursors.push({ pos, pos, cur.target_col });
	}
	self.normalize_cursors(keeps_columns: true);
}

<* The first `query` that no selection touches. *>
fn BytePos? Document.find_unselected(&self, String query)
{
	foreach (found : self.table.find_all(query, case_sensitive: true))
	{
		if (!self.is_selected(found, found + query.len)) return found;
	}
	return NOT_FOUND~;
}

fn void Document.step_history(&self, bool is_undo)
{
	if (!self.table.step_history(&self.cursors, is_undo)) return;
	self.last_edit = OTHER;
	self.rebuild_line_index();
	self.mark_modified();
}

<* How much of `total` rows is above the first one on screen, up to 1 for the last page. *>
fn float get_scroll_ratio(int first, int visible, int total) => min(1.0f, (float)first / max(1, total - visible));

<* The thumb of a scrollbar for more rows than are visible. *>
fn IntRect get_scroll_thumb(IntRect track, int first, int visible, int total)
{
	int height = max(config::LAYOUT_METRICS.scrollbar_min_thumb_h, track.height * visible / total);
	int free_height = track.height - height;
	return { track.x, track.y + (int)(free_height * get_scroll_ratio(first, visible, total)), track.width, height };
}

<* The first row on screen when a thumb that can move `free_height` is at `offset`. *>
fn int get_dragged_row(int offset, int free_height, int visible, int total)
{
	float ratio = math::clamp((float)offset / max(1, free_height), 0.0f, 1.0f);
	return (int)math::round(ratio * max(0, total - visible));
}

struct Tab
{
	Document doc;
	bool is_paste_target;
	int scroll_line;
	int scroll_col;
}

fn void Tab.ensure_pos_visible(&self, BytePos pos, LayoutMetrics* lm)
{
	LineCol shown = self.doc.get_line_col(pos);
	self.scroll_line = math::clamp(self.scroll_line, shown.line - lm.visible_lines + 1, shown.line);
	self.scroll_col = math::clamp(self.scroll_col, shown.col - lm.visible_cols + 1, shown.col);
}

fn void Tab.ensure_cursor_visible(&self, LayoutMetrics* lm) => self.ensure_pos_visible(self.doc.primary_cursor().pos, lm);

<*
 How much of the document is above the window, up to 1 for the last page.

 @param [&in] lm
*>
fn float Tab.get_scroll_ratio(&self, LayoutMetrics* lm)
{
	return get_scroll_ratio(self.scroll_line, lm.visible_lines, self.doc.get_total_lines());
}

<*
 The thumb of the scrollbar in a document that does not fit.

 @param [&in] lm
*>
fn IntRect Tab.get_scrollbar_thumb(&self, LayoutMetrics* lm)
{
	return get_scroll_thumb(lm.scrollbar_rect, self.scroll_line, lm.visible_lines, self.doc.get_total_lines());
}

<*
 How many pixels of the minimap are above its top.

 @param [&in] lm
*>
fn int Tab.get_minimap_scroll(&self, LayoutMetrics* lm)
{
	int total_lines = self.doc.get_total_lines();
	int hidden_height = max(0, total_lines * config::LAYOUT_METRICS.minimap_line_h - lm.minimap_rect.height);
	return (int)(self.get_scroll_ratio(lm) * hidden_height);
}

<*
 The box around the visible lines in the minimap.

 @param [&in] lm
*>
fn IntRect Tab.get_minimap_view(&self, LayoutMetrics* lm)
{
	const CONFIG = config::LAYOUT_METRICS;
	IntRect area = lm.minimap_rect;
	int height = max(CONFIG.minimap_min_thumb_h, lm.visible_lines * CONFIG.minimap_line_h);
	int offset = self.scroll_line * CONFIG.minimap_line_h - self.get_minimap_scroll(lm);
	return { area.x, area.y + math::clamp(offset, 0, max(0, area.height - height)), area.width, height };
}

<*
 Moves the thumb of the scrollbar to `y`.

 @param [&in] lm
*>
fn void Tab.drag_scrollbar(&self, int y, LayoutMetrics* lm)
{
	self.scroll_to_thumb(y, self.get_scrollbar_thumb(lm), lm.scrollbar_rect.height, lm);
}

<*
 Moves the box of the minimap to `y`. In a short document it only goes as far as the code.

 @param [&in] lm
*>
fn void Tab.drag_minimap(&self, int y, LayoutMetrics* lm)
{
	int code_height = self.doc.get_total_lines() * config::LAYOUT_METRICS.minimap_line_h;
	self.scroll_to_thumb(y, self.get_minimap_view(lm), min(lm.minimap_rect.height, code_height), lm);
}

<*
 Scrolls so that `thumb`, which moves in a track of `track_height`, gets to `y`.

 @param [&in] lm
*>
fn void Tab.scroll_to_thumb(&self, int y, IntRect thumb, int track_height, LayoutMetrics* lm)
{
	if (y == thumb.y) return;
	self.scroll_line = get_dragged_row(y - lm.tab_bar_height, track_height - thumb.height, lm.visible_lines, self.doc.get_total_lines());
}

fn void? reload_tab(Tab* tab)
{
	reload_document(&tab.doc)!;
	tab.scroll_line = min(tab.scroll_line, tab.doc.get_total_lines() - 1);
}

<*
 The position closest to a point of the window.

 @param [&in] lm
*>
fn BytePos Tab.get_text_pos(&self, GfxPoint point, LayoutMetrics* lm)
{
	int line = (point.y - lm.text_start_y) / lm.line_height + self.scroll_line;
	int col = (point.x - lm.text_start_x + lm.char_width / 2) / lm.char_width + self.scroll_col;
	return self.doc.get_pos_from_line_col(line, col);
}

<*
 Puts the cursor at a line and column, both counted from 0, and scrolls to it.

 @param [&in] lm
*>
fn void Tab.goto(&self, int line, int col, LayoutMetrics* lm)
{
	self.goto_pos(self.doc.get_pos_from_line_col(line, col), lm);
}

fn void Tab.goto_pos(&self, BytePos pos, LayoutMetrics* lm)
{
	self.doc.set_cursor(pos);
	self.ensure_cursor_visible(lm);
}

fn void Tab.select_match(&self, BytePos start, sz len, LayoutMetrics* lm)
{
	self.doc.select(start, start + len);
	self.ensure_cursor_visible(lm);
}

<*
 Selects the word at the cursor or, if there is a selection, adds the next text like it.

 @param [&in] lm
*>
fn void Tab.add_next_occurrence(&self, LayoutMetrics* lm)
{
	Document* doc = &self.doc;
	Cursor* primary = doc.primary_cursor();
	if (!primary.has_selection())
	{
		TextRange word = get_word_bounds(&doc.table, primary.pos);
		if (word.start < word.end) self.select_match(word.start, word.end - word.start, lm);
		return;
	}

	String query = doc.table.get_slice(primary.sel_start(), primary.sel_end());
	BytePos last_end = 0;
	foreach (&cur : doc.cursors) last_end = max(last_end, cur.sel_end());
	if (try found = doc.table.find_forward(last_end, query, case_sensitive: true) ?? doc.find_unselected(query))
	{
		doc.cursors.push({ .pos = found + query.len, .anchor = found });
		doc.normalize_cursors();
		self.ensure_pos_visible(found + query.len, lm);
	}
}
