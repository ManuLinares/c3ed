module c3ed;
import std;

const LayoutMetrics TEST_LAYOUT = { .visible_lines = 30, .visible_cols = 80 };

fn Path make_test_dir(String name)
{
	Path dir = path::temp_directory(tmem)!!.tappend(string::tformat("c3ed_%s_%d", name, time::now()))!!;
	path::mkdir(dir)!!;
	return dir;
}

fn String make_lines(int count)
{
	DString text;
	text.tinit();
	for (int line = 0; line < count; line++) text.appendf("line %d\n", line);
	return text.str_view();
}

fn void visit(Editor* ed, int line)
{
	LayoutMetrics lm = TEST_LAYOUT;
	ed.active_tab().goto(line, 2, &lm);
	ed.history.record(ed.active_doc());
}

fn void check_place(Editor* ed, int step, String path, int line)
{
	LayoutMetrics lm = TEST_LAYOUT;
	go_to_place(ed, step, &lm);
	ed.history.record(ed.active_doc());
	Document* doc = ed.active_doc();
	test::eq(doc.filepath, path);
	test::eq(doc.get_line(doc.primary_cursor().pos), line);
}

fn void going_back_and_forward_visits_the_places() @test => @pool()
{
	Path dir = make_test_dir("places");
	defer (void)path::rmtree(dir);
	String one = dir.tappend("one.c3")!!;
	String two = dir.tappend("two.c3")!!;
	file::save(one, make_lines(200))!!;
	file::save(two, make_lines(200))!!;
	Editor ed;
	ed.init(dir);
	defer ed.free();

	open_file(&ed, one);
	visit(&ed, 0);
	visit(&ed, 5);
	visit(&ed, 100);
	ed.history.has_jumped = true;
	visit(&ed, 103);
	open_file(&ed, two);
	visit(&ed, 50);

	check_place(&ed, 1, two, 50);
	check_place(&ed, -1, one, 103);
	test::eq(ed.active_doc().primary_cursor().pos, ed.active_doc().get_line_start_of_line(103) + 2);
	check_place(&ed, -1, one, 100);
	check_place(&ed, -1, one, 5);
	check_place(&ed, -1, one, 5);
	check_place(&ed, 1, one, 100);
	check_place(&ed, 1, one, 103);
	check_place(&ed, 1, two, 50);
	close_tab(&ed, 1);
	ed.history.record(ed.active_doc());
	check_place(&ed, -1, two, 50);

	check_place(&ed, -1, one, 103);
	check_place(&ed, -1, one, 100);
	visit(&ed, 20);
	check_place(&ed, 1, one, 20);
	check_place(&ed, -1, one, 100);
}

fn void lost_places_are_skipped() @test => @pool()
{
	Path dir = make_test_dir("lost");
	defer (void)path::rmtree(dir);
	String one = dir.tappend("one.c3")!!;
	String two = dir.tappend("two.c3")!!;
	file::save(one, make_lines(200))!!;
	file::save(two, make_lines(200))!!;
	Editor ed;
	ed.init(dir);
	defer ed.free();
	open_file(&ed, one);
	visit(&ed, 150);
	ed.open_untitled("scratch");
	visit(&ed, 0);
	open_file(&ed, two);
	visit(&ed, 0);
	visit(&ed, 100);
	file::delete(two)!!;
	close_tab(&ed, 1);
	close_tab(&ed, 1);
	ed.history.record(ed.active_doc());
	ed.active_tab().doc.select(0, ed.active_doc().table.len());
	ed.active_doc().insert_text("a\nb");
	visit(&ed, 0);
	check_place(&ed, -1, one, 1);
	test::eq(ed.tabs.len(), 1);
	for (int count = 0; count < 200; count++)
	{
		ed.history.has_jumped = true;
		visit(&ed, count % 2);
	}
	test::eq(ed.history.places.len(), MAX_PLACES);
	test::eq(ed.history.index, MAX_PLACES - 1);
}
