module c3ed;
import std;

fn void start_with_backups(Editor* ed, String dir)
{
	ed.init(dir);
	ed.backups.open(string::tformat("%s/backup", dir))!!;
}

fn void write_due_backups(Editor* ed)
{
	foreach (&tab : ed.tabs)
	{
		if (tab.doc.backup_due) tab.doc.backup_due = 1e-9;
	}
	update_backups(ed);
}

fn int count_backups(Editor* ed)
{
	return (int)path::ls(tmem, (Path)ed.backups.dir)!!.len() - 1;
}

fn void unsaved_text_survives_a_crash() @test => @pool()
{
	Path dir = make_test_dir("backup");
	defer (void)path::rmtree(dir);
	String saved = dir.tappend("with space é.c3")!!;
	String gone = dir.tappend("gone.c3")!!;
	file::save(saved, "one\ntwo\n")!!;
	file::save(gone, "gone")!!;

	Editor crashed;
	start_with_backups(&crashed, dir);
	open_file(&crashed, saved);
	crashed.active_doc().insert_text("new ");
	open_file(&crashed, gone);
	crashed.active_doc().insert_text("not ");
	crashed.open_untitled();
	crashed.active_doc().insert_text("first\n\nline 1 2 3\n");
	crashed.open_untitled("not changed");
	update_backups(&crashed);
	test::eq(count_backups(&crashed), 0);
	write_due_backups(&crashed);
	test::eq(count_backups(&crashed), 3);
	crashed.tabs[2].doc.insert_text("second");
	write_due_backups(&crashed);
	test::eq(count_backups(&crashed), 3);
	crashed.free();
	file::delete(gone)!!;

	Editor ed;
	start_with_backups(&ed, dir);
	defer ed.free();
	restore_backups(&ed);
	test::eq(ed.status, "RESTORED 3 UNSAVED FILES");
	test::eq(ed.tabs.len(), 3);
	foreach (&tab : ed.tabs)
	{
		Document* doc = &tab.doc;
		assert(doc.is_modified);
		switch (doc.filepath)
		{
			case saved:
				test::eq(doc.table.get_text(), "new one\ntwo\n");
				doc.step_history(is_undo: true);
				test::eq(doc.table.get_text(), "one\ntwo\n");
				doc.step_history(is_undo: false);
			case gone:
				test::eq(doc.table.get_text(), "not gone");
			default:
				test::eq(doc.table.get_text(), "first\n\nline 1 2 3\nsecond");
				assert(!doc.is_file_specified);
		}
	}

	while (ed.tabs.len() > 1) close_tab(&ed, 0);
	test::eq(count_backups(&ed), 1);
	assert(save_document(&ed, ed.active_doc(), saved));
	update_backups(&ed);
	test::eq(count_backups(&ed), 0);
}

fn void a_restored_file_that_changed_since_is_asked_about() @test => @pool()
{
	Path dir = make_test_dir("backup_changed");
	defer (void)path::rmtree(dir);
	String filepath = dir.tappend("a.c3")!!;
	file::save(filepath, "disk")!!;
	Editor crashed;
	start_with_backups(&crashed, dir);
	open_file(&crashed, filepath);
	crashed.active_doc().insert_text("mine ");
	crashed.active_doc().last_disk_mtime = (Time)1;
	write_due_backups(&crashed);
	crashed.free();

	Editor ed;
	start_with_backups(&ed, dir);
	defer ed.free();
	restore_backups(&ed);
	poll_disk_changes(&ed, config::TIMING.file_watcher_interval);
	test::eq(ed.modal.kind, ModalKind.CONFIRM_DISK_RELOAD);
	answer_question(&ed, YES);
	test::eq(ed.active_doc().table.get_text(), "disk");
	update_backups(&ed);
	test::eq(count_backups(&ed), 0);
}

fn void broken_and_useless_backups_are_not_restored() @test => @pool()
{
	Path dir = make_test_dir("backup_broken");
	defer (void)path::rmtree(dir);
	String filepath = dir.tappend("a.c3")!!;
	file::save(filepath, "same")!!;
	Editor ed;
	start_with_backups(&ed, dir);
	defer ed.free();
	String[*] broken = { "", "text", "\n", "100 0 false a.c3\nshort", "x 0 false a.c3\ntext", "4 0 false\ntext" };
	foreach (idx, content : broken) file::save(string::tformat("%s/%d", ed.backups.dir, idx + 1), content)!!;
	restore_backups(&ed);
	test::eq(ed.tabs.len(), 0);
	test::eq(count_backups(&ed), 6);
	file::save(string::tformat("%s/9", ed.backups.dir), string::tformat("4 0 true %s\nsame", filepath))!!;
	restore_backups(&ed);
	test::eq(ed.tabs.len(), 1);
	assert(!ed.active_doc().is_modified);
	update_backups(&ed);
	test::eq(count_backups(&ed), 6);
	ed.active_doc().insert_text("x");
	write_due_backups(&ed);
	test::eq(count_backups(&ed), 7);
}

fn void a_second_editor_leaves_the_backups_alone() @test => @pool()
{
	Path dir = make_test_dir("backup_lock");
	defer (void)path::rmtree(dir);
	Editor first;
	start_with_backups(&first, dir);
	first.open_untitled();
	first.active_doc().insert_text("text");
	write_due_backups(&first);

	Editor second;
	second.init(dir);
	assert(@catch(second.backups.open(first.backups.dir)) == io::BUSY);
	restore_backups(&second);
	test::eq(second.tabs.len(), 0);
	second.open_untitled();
	second.active_doc().insert_text("other");
	write_due_backups(&second);
	second.free();
	test::eq(count_backups(&first), 1);
	first.free();

	start_with_backups(&second, dir);
	restore_backups(&second);
	test::eq(second.active_doc().table.get_text(), "text");
	second.free();
}
