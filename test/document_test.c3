module c3ed;
import std, lsp;

fn void new_document(Document* doc, String text) @local
{
	doc.init("test.c3", content: text.copy(mem));
}

fn void check_line_index(Document* doc) @local
{
	List{BytePos} starts;
	starts.tinit();
	starts.add_all(&doc.line_starts);
	List{LongToken} tokens;
	tokens.tinit();
	tokens.add_all(&doc.long_tokens);
	doc.rebuild_line_index();
	test::eq(starts.len(), doc.line_starts.len());
	test::eq(tokens.len(), doc.long_tokens.len());
	foreach (idx, start : starts) test::eq(start, doc.line_starts[idx]);
	foreach (idx, &token : tokens)
	{
		test::eq(token.start, doc.long_tokens[idx].start);
		test::eq(token.end, doc.long_tokens[idx].end);
	}

	String text = doc.table.get_text();
	TokenType[] whole = mem::talloc_array(TokenType, text.len);
	syntax::get_types(text, whole);
	foreach (idx, start : starts)
	{
		TokenType[] types = mem::talloc_array(TokenType, doc.get_line_end(start) - start);
		doc.get_token_types(start, types);
		foreach (offset, type : types) test::eq(type.ordinal, whole[start + offset].ordinal);
	}
}

fn void random_edits_match_plain_text() @test
{
	const String[*] INSERTS = { "", "a", "\n", "one\ntwo\n", "/*", "*/", "<*", "*>", "`", "\"", "é" };
	Lcg64Random random;
	random::seed(&random, 1);
	Document doc;
	new_document(&doc, "first\nsecond /* x\nthird */\n");
	defer doc.free();

	for (int step = 0; step < 500; step++)
	{
		@pool()
		{
			String before = doc.table.get_text().tcopy();
			BytePos start = random::next(&random, before.len + 1);
			BytePos end = min(start + random::next(&random, 6), before.len);
			String inserted = INSERTS[random::next(&random, INSERTS.len)];

			doc.table.begin_transaction(&doc.cursors);
			doc.edit(start, end, inserted);
			bool changed = doc.table.end_transaction(&doc.cursors);

			String after = string::tformat("%s%s%s", before[:start], inserted, before[end..]);
			test::eq(doc.table.get_text(), after);
			check_line_index(&doc);
			if (changed)
			{
				doc.step_history(is_undo: true);
				test::eq(doc.table.get_text(), before);
				doc.step_history(is_undo: false);
				test::eq(doc.table.get_text(), after);
			}
		};
	}
}

fn void search_ignores_case_past_piece_end() @test
{
	Document doc;
	new_document(&doc, "xbc");
	defer doc.free();
	doc.set_cursor(0);
	doc.insert_text("a");
	doc.insert_text("Z");
	PieceTable* table = &doc.table;
	test::eq(table.get_text(), "aZxbc");
	test::@error(table.find_forward(0, "axbc", case_sensitive: false), NOT_FOUND);
	test::eq(table.find_forward(0, "AZX", case_sensitive: false)!!, 0);
	test::eq(table.find_backward(5, "zXb", case_sensitive: false)!!, 1);
	test::@error(table.find_backward(5, "zXb", case_sensitive: true), NOT_FOUND);
	test::eq(table.find_all("z", case_sensitive: false, start: 0, end: 1).len, 0);
	test::eq(table.find_all("Z", case_sensitive: true).len, 1);
}

fn void lines_move_and_come_back() @test
{
	Document doc;
	new_document(&doc, "one\ntwo\nthree");
	defer doc.free();
	doc.set_cursor(5);
	doc.move_lines_vertical(move_up: true);
	test::eq(doc.table.get_text(), "two\none\nthree");
	test::eq(doc.primary_cursor().pos, 1);
	doc.move_lines_vertical(move_up: false);
	doc.move_lines_vertical(move_up: false);
	test::eq(doc.table.get_text(), "one\nthree\ntwo");
	test::eq(doc.primary_cursor().pos, 11);
}

fn void brackets_match_both_ways() @test
{
	Document doc;
	new_document(&doc, "f(a[(1)], b)");
	defer doc.free();
	doc.set_cursor(1);
	doc.jump_to_matching_bracket(select: false);
	test::eq(doc.primary_cursor().pos, 11);
	doc.jump_to_matching_bracket(select: false);
	test::eq(doc.primary_cursor().pos, 1);
}

fn void backspace_at_start_changes_nothing() @test
{
	Document doc;
	new_document(&doc, "text");
	defer doc.free();
	doc.delete_to(&get_prev_char_pos);
	assert(!doc.is_modified);
}

<* The byte offset of a position the language server counts in UTF-16 units. *>
fn sz get_offset(String text, LspPosition position) @local
{
	sz offset;
	for (sz line = 0; line < position.line; line++) offset += text[offset..].index_of_char('\n')!! + 1;
	for (sz units = 0; units < position.character;)
	{
		sz len = text[offset] >= 0xF0 ? 4 : text[offset] >= 0xE0 ? 3 : text[offset] >= 0xC0 ? 2 : 1;
		units += len == 4 ? 2 : 1;
		offset += len;
	}
	return offset;
}

fn void server_edits_rebuild_the_text() @test => @pool()
{
	const String[*] INSERTS = { "", "a", "\n", "one\ntwo\n", "é", "😀", "€x" };
	Lcg64Random random;
	random::seed(&random, 2);
	Document doc;
	new_document(&doc, "first 😀 é\nsecond\n");
	defer doc.free();
	doc.uri = "file:///test.c3".copy(mem);
	doc.clear_pending_edits();
	String mirror = doc.table.get_text().tcopy();

	for (int step = 0; step < 300; step++)
	{
		sz start = random::next(&random, mirror.len + 1);
		sz end = min(start + random::next(&random, 6), mirror.len);
		while (start > 0 && start < mirror.len && (mirror[start] & 0xC0) == 0x80) start--;
		while (end < mirror.len && (mirror[end] & 0xC0) == 0x80) end++;
		doc.table.begin_transaction(&doc.cursors);
		doc.edit(start, end, INSERTS[random::next(&random, INSERTS.len)]);
		doc.table.end_transaction(&doc.cursors);
		foreach (&edit : doc.pending_edits)
		{
			sz from = get_offset(mirror, edit.range.start);
			sz to = get_offset(mirror, edit.range.end);
			mirror = string::tformat("%s%s%s", mirror[:from], edit.text, mirror[to..]);
		}
		doc.clear_pending_edits();
		test::eq(mirror, doc.table.get_text());
	}
	for (sz pos = 0; pos <= mirror.len; pos++)
	{
		if (pos < mirror.len && (mirror[pos] & 0xC0) == 0x80) continue;
		test::eq(doc.get_pos_from_lsp(doc.get_lsp_position(pos)), pos);
	}
	doc.step_history(is_undo: true);
	test::@check(!doc.pending_edits.len(), "undo sends the whole text");
}

fn void formatting_keeps_the_cursor_at_its_code() @test => @pool()
{
	const String SOURCE = "fn void a(){\n  foo( 1 );\n}\nint  b;\n";
	const String FORMATTED = "fn void a()\n{\n\tfoo(1);\n}\nint b;\n";
	const String[*] CURSORS = { "foo", "1", ";\n}", "}\nint", "b;" };
	TextEdit[*] edits = {
		{ { { 0, 0 }, { 2, 0 } }, "fn void a()\n{\n\tfoo(1);\n" },
		{ { { 3, 0 }, { 4, 0 } }, "int b;\n" },
	};
	foreach (code : CURSORS)
	{
		Document doc;
		new_document(&doc, SOURCE);
		defer doc.free();
		doc.set_cursor(SOURCE.index_of(code)!!);
		doc.apply_server_edits(&edits);
		test::eq(doc.table.get_text(), FORMATTED);
		test::eq(doc.primary_cursor().pos, FORMATTED.index_of(code)!!);
		check_line_index(&doc);
		doc.step_history(is_undo: true);
		test::eq(doc.table.get_text(), SOURCE);
	}
}

fn void formatting_typed_text_can_grow_the_buffer() @test => @pool()
{
	Document doc;
	new_document(&doc, "");
	defer doc.free();
	doc.insert_text("int  first;");
	doc.set_cursor(5);
	DString formatted = dstring::temp("int first;");
	formatted.append_repeat('/', 2 * DEFAULT_ADD_CAPACITY);
	TextEdit[*] edits = { { { { 0, 0 }, { 0, 11 } }, formatted.str_view() } };
	doc.apply_server_edits(&edits);
	test::eq(doc.primary_cursor().pos, 4);
}

fn void moving_down_keeps_the_column() @test
{
	Document doc;
	new_document(&doc, "long line\n\n\tlong line");
	defer doc.free();
	doc.set_cursor(6);
	for (int step = 0; step < 2; step++)
	{
		doc.@move_cursors(selects: false, keeps_columns: true; cur)
		{
			cur.pos = doc.get_pos_from_line_col(doc.get_line(cur.pos) + 1, cur.target_col);
		};
	}
	test::eq(doc.get_line_col(doc.primary_cursor().pos).col, 6);
	test::eq(doc.primary_cursor().pos, 14);
}

fn void line_commands_edit_every_selected_line() @test
{
	const String SOURCE = "\tone\n\n  two\nthree";
	Document doc;
	new_document(&doc, SOURCE);
	defer doc.free();
	doc.select(0, 9);
	doc.toggle_comment();
	test::eq(doc.table.get_text(), "\t// one\n// \n  // two\nthree");
	doc.toggle_comment();
	test::eq(doc.table.get_text(), SOURCE);
	doc.outdent_block();
	test::eq(doc.table.get_text(), "one\n\ntwo\nthree");
	doc.indent_block();
	test::eq(doc.table.get_text(), "\tone\n\t\n\ttwo\nthree");
	doc.delete_line();
	test::eq(doc.table.get_text(), "three");
	check_line_index(&doc);
	doc.delete_line();
	test::eq(doc.table.get_text(), "");
}

fn void enter_and_brackets_follow_the_code() @test
{
	Document doc;
	new_document(&doc, "\tif (a) ");
	defer doc.free();
	doc.set_cursor(doc.table.len());
	doc.insert_char("{");
	test::eq(doc.table.get_text(), "\tif (a) {}");
	doc.handle_enter();
	test::eq(doc.table.get_text(), "\tif (a) {\n\t\t\n\t}");
	test::eq(doc.primary_cursor().pos, 12);
	doc.insert_char("(");
	doc.insert_char(")");
	test::eq(doc.table.get_text(), "\tif (a) {\n\t\t()\n\t}");
	test::eq(doc.primary_cursor().pos, 14);
	doc.insert_text("x");
	doc.step_history(is_undo: true);
	test::eq(doc.table.get_text(), "\tif (a) {\n\t\t()\n\t}");
}

fn void every_cursor_types_and_deletes() @test
{
	Document doc;
	new_document(&doc, "é a\né b\né c");
	defer doc.free();
	doc.set_cursor(2);
	doc.add_cursor_vertical(above: false);
	doc.add_cursor_vertical(above: false);
	test::eq(doc.cursors.len(), 3);
	doc.insert_text("12");
	test::eq(doc.table.get_text(), "é12 a\né12 b\né12 c");
	doc.delete_to(&get_prev_word_pos);
	test::eq(doc.table.get_text(), " a\n b\n c");
	doc.step_history(is_undo: true);
	doc.step_history(is_undo: true);
	test::eq(doc.table.get_text(), "é a\né b\né c");
	test::eq(doc.cursors.len(), 3);
}

fn void deleting_the_last_lines_leaves_no_blank_one() @test
{
	Document doc;
	new_document(&doc, "one\r\n\r\ntwo\r\nthree");
	defer doc.free();
	doc.select(6, doc.table.len());
	doc.delete_line();
	test::eq(doc.table.get_text(), "one");
	check_line_index(&doc);
	doc.step_history(is_undo: true);
	doc.outdent_block();
	doc.step_history(is_undo: true);
	test::eq(doc.table.get_text(), "one\r\n\r\ntwo\r\nthree");
}

fn void type_text(Document* doc, String text)
{
	foreach (c : text)
	{
		if (c == '\n')
		{
			doc.handle_enter();
			continue;
		}
		doc.insert_char(string::tformat("%c", c));
	}
}

fn void check_history(Document* doc, String[] texts)
{
	foreach_r (text : texts[..^2])
	{
		doc.step_history(is_undo: true);
		test::eq(doc.table.get_text(), text);
		check_line_index(doc);
	}
	foreach (text : texts[1..])
	{
		doc.step_history(is_undo: false);
		test::eq(doc.table.get_text(), text);
		check_line_index(doc);
	}
}

fn void typing_is_undone_by_words() @test => @pool()
{
	Document doc;
	new_document(&doc, "");
	defer doc.free();
	type_text(&doc, "one two  three\nfour");
	check_history(&doc, { "", "one", "one two", "one two  ", "one two  three", "one two  three\nfour" });
	test::eq(doc.primary_cursor().pos, doc.table.len());
}

fn void moving_the_cursor_ends_an_undo_step() @test => @pool()
{
	Document doc;
	new_document(&doc, "");
	defer doc.free();
	type_text(&doc, "abcd");
	check_history(&doc, { "", "abcd" });
	doc.set_cursor(0);
	type_text(&doc, "x");
	doc.set_cursor(3);
	type_text(&doc, "yz");
	check_history(&doc, { "", "abcd", "xabcd", "xabyzcd" });
}

fn void deleting_is_undone_as_a_whole() @test => @pool()
{
	Document doc;
	new_document(&doc, "");
	defer doc.free();
	type_text(&doc, "abcdef");
	for (int count = 0; count < 2; count++) doc.delete_to(&get_prev_char_pos, DELETE_LEFT);
	doc.set_cursor(0);
	for (int count = 0; count < 2; count++) doc.delete_to(&get_next_char_pos, DELETE_RIGHT);
	type_text(&doc, "z");
	check_history(&doc, { "", "abcdef", "abcd", "cd", "zcd" });
	doc.step_history(is_undo: true);
	type_text(&doc, "k");
	doc.step_history(is_undo: true);
	test::eq(doc.table.get_text(), "cd");
}

fn void brackets_and_cursors_keep_their_undo_steps() @test => @pool()
{
	Document doc;
	new_document(&doc, "a\nb");
	defer doc.free();
	doc.set_cursor(1);
	doc.add_cursor_vertical(above: false);
	type_text(&doc, "(xy) z");
	test::eq(doc.table.get_text(), "a(xy) z\nb(xy) z");
	check_history(&doc, { "a\nb", "a(xy)\nb(xy)", "a(xy) z\nb(xy) z" });
	test::eq(doc.cursors.len(), 2);
}
