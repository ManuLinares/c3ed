module c3ed;
import std, lsp;

fn TextEdit make_edit(sz line, sz start, sz end, String text)
{
	return { .range = { { line, start }, { line, end } }, .newText = text };
}

fn Document* open_as_known(Editor* ed, String path)
{
	open_file(ed, path);
	Document* doc = ed.active_doc();
	doc.uri = get_file_uri(path).copy(mem);
	doc.clear_pending_edits();
	return doc;
}

fn void renaming_changes_every_file_or_none() @test => @pool()
{
	Path dir = make_test_dir("rename");
	defer (void)path::rmtree(dir);
	String saved = dir.tappend("saved.c3")!!;
	String unsaved = dir.tappend("unsaved.c3")!!;
	String closed = dir.tappend("closed.c3")!!;
	file::save(saved, "foo(foo);")!!;
	file::save(unsaved, "ñ foo\nfoo")!!;
	file::save(closed, "foo\r\n\tfoo foo\r\n")!!;
	Editor ed;
	ed.init(dir);
	defer ed.free();
	ed.modal.set_old_name("foo");
	open_as_known(&ed, saved);
	Document* changed = open_as_known(&ed, unsaved);
	changed.set_cursor(changed.table.len());
	changed.insert_text(" more");
	TextEdit[*] saved_edits = { make_edit(0, 4, 7, "bar_baz"), make_edit(0, 0, 3, "bar_baz") };
	TextEdit[*] unsaved_edits = { make_edit(0, 2, 5, "bar_baz"), make_edit(1, 0, 3, "bar_baz") };
	TextEdit[*] closed_edits = { make_edit(1, 5, 8, "bar_baz"), make_edit(0, 0, 3, "bar_baz"), make_edit(1, 1, 4, "bar_baz") };
	TextDocumentEdit[*] edits = {
		{ { .uri = get_file_uri(saved) }, &saved_edits },
		{ { .uri = get_file_uri(unsaved) }, &unsaved_edits },
		{ { .uri = get_file_uri(closed) }, &closed_edits }
	};

	file::save(closed, "foo\r\n\tfo foo\r\n")!!;
	apply_rename(&ed, &edits);
	test::eq(ed.status, "RENAME FAILED: THE CODE HAS CHANGED");
	test::eq((String)file::load(tmem, saved)!!, "foo(foo);");
	test::eq(ed.tabs[0].doc.table.get_text(), "foo(foo);");
	test::eq(ed.tabs[1].doc.table.get_text(), "ñ foo\nfoo more");

	file::save(closed, "foo\r\n\tfoo foo\r\n")!!;
	apply_rename(&ed, &edits);
	test::eq(ed.status, "RENAMED 7 PLACES IN 3 FILES");
	test::eq((String)file::load(tmem, saved)!!, "bar_baz(bar_baz);");
	test::eq((String)file::load(tmem, closed)!!, "bar_baz\r\n\tbar_baz bar_baz\r\n");
	test::eq((String)file::load(tmem, unsaved)!!, "ñ foo\nfoo");
	test::eq(ed.tabs[1].doc.table.get_text(), "ñ bar_baz\nbar_baz more");
	assert(!ed.tabs[0].doc.is_modified && ed.tabs[1].doc.is_modified);
	test::eq(ed.tabs.len(), 2);
	ed.tabs[1].doc.step_history(is_undo: true);
	test::eq(ed.tabs[1].doc.table.get_text(), "ñ foo\nfoo more");

	apply_rename(&ed, {});
	test::eq(ed.status, "CANNOT RENAME THIS");
	file::delete(closed)!!;
	apply_rename(&ed, &edits);
	test::eq(ed.status, "RENAME FAILED: THE CODE HAS CHANGED");
}

fn void the_name_at_the_cursor_is_renamed() @test
{
	Editor ed;
	ed.init(".");
	defer ed.free();
	ed.open_untitled("@swap(#left, $SIZE); + x");
	BytePos[*] positions = { 0, 3, 5, 6, 11, 13, 24 };
	String[*] names = { "@swap", "@swap", "@swap", "#left", "#left", "$SIZE", "x" };
	foreach (idx, pos : positions)
	{
		ed.active_doc().set_cursor(pos);
		ed.ask_new_name();
		test::eq(ed.modal.kind, ModalKind.RENAME);
		test::eq(ed.modal.input.view(), names[idx]);
		ed.modal.close();
	}
	ed.active_doc().set_cursor(21);
	ed.ask_new_name();
	test::eq(ed.modal.kind, ModalKind.NONE);
	test::eq(ed.status, "NOTHING TO RENAME");

	ed.active_doc().set_cursor(3);
	ed.ask_new_name();
	ed.modal.input.set_text("a b");
	request_rename(&ed);
	test::eq(ed.status, "NOT A NAME");
}

fn void references_show_their_lines() @test => @pool()
{
	Path dir = make_test_dir("references");
	defer (void)path::rmtree(dir);
	String open = dir.tappend("a.c3")!!;
	String closed = dir.tappend("b.c3")!!;
	file::save(open, "one\n\ttwo")!!;
	file::save(closed, "three\r\n\tfour\r\n")!!;
	Editor ed;
	ed.init(dir);
	defer ed.free();
	Document* doc = open_as_known(&ed, open);
	doc.set_cursor(doc.table.len());
	doc.insert_text(" unsaved");
	show_references(&ed, {
		{ get_file_uri(closed), { { 1, 1 }, { 1, 5 } } },
		{ get_file_uri(closed), { { 9, 1 }, { 9, 5 } } },
		{ get_file_uri(open), { { 1, 1 }, { 1, 4 } } }
	});
	PanelList* references = &ed.references;
	test::eq(references.items.len(), 3);
	test::eq(references.items[0].get_label(ed.workspace.root_dir), "a.c3:2:2: two unsaved");
	test::eq(references.items[1].get_label(ed.workspace.root_dir), "b.c3:2:2: four");
	test::eq(references.items[2].get_label(ed.workspace.root_dir), "b.c3:10:2: ");
	assert(ed.terminal.is_open && ed.terminal.view == REFERENCES);
	test::eq(ed.get_panel_title(REFERENCES), "REFERENCES (3)");
	show_references(&ed, {});
	test::eq(references.items.len(), 3);
	test::eq(ed.status, "NO REFERENCES");
}
