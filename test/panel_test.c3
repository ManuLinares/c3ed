module c3ed;
import std, lsp;

struct LinkCase
{
	String text;
	String path;
	int line;
	int col;
}

fn void output_links_to_files() @test => @pool()
{
	Path dir = make_test_dir("links");
	defer (void)path::rmtree(dir);
	String file = dir.tappend("a b.c3")!!;
	file::save(file, "text")!!;
	String windows = dir.tappend("w.c3")!!;
	file::save(windows, "text")!!;
	LinkCase[*] cases = {
		{ string::tformat("%s:4:2: error: 'foo' could not be found", file), file, 4, 2 },
		{ string::tformat("  in main.main (%s:12) [app]", file), file, 12, 1 },
		{ string::tformat("(%s:7:3) Error", file), file, 7, 3 },
		{ string::tformat("at 12:30:15 opened %s:9", windows), windows, 9, 1 },
		{ string::tformat("%s:4:", windows), windows, 4, 1 },
	};
	foreach (link_case : cases)
	{
		FileLink link = find_file_link(link_case.text)!!;
		test::eq(link.path, link_case.path);
		test::eq(link.line, link_case.line);
		test::eq(link.col, link_case.col);
		assert(link_case.text.contains(link.text));
	}
	String[*] others = { "", ":", "12:30:15", "no such file.c3:4:2", string::tformat("%s: text", file), string::tformat("%s:999999999999:1", file), string::tformat("%s:4", (String)dir) };
	foreach (text : others) assert(@catch(find_file_link(text)), "%s", text);
}

fn void a_click_on_the_output_opens_its_file() @test => @pool()
{
	Path dir = make_test_dir("click");
	defer (void)path::rmtree(dir);
	String file = dir.tappend("a.c3")!!;
	file::save(file, "one\n\ttwo\nthree")!!;
	LayoutMetrics lm = {
		.char_width = 10, .line_height = 20, .screen_w = 1000, .visible_lines = 30, .visible_cols = 80,
		.terminal_rows = 5, .terminal_rect = { 0, 500, 1000, 128 }, .terminal_text = { 14, 528 }
	};
	Editor ed;
	ed.init(dir);
	defer ed.free();
	ed.open_untitled("start");
	ed.terminal.is_open = true;
	ed.terminal.append_line("nothing");
	ed.terminal.append_line(string::tformat("%s:2:3: error", file));
	ed.terminal.append_line(string::tformat("%s:99:99: error", file));

	click_panel(&ed, { 30, 530 }, &lm);
	open_clicked_link(&ed, &lm);
	click_panel(&ed, { 30, 610 }, &lm);
	open_clicked_link(&ed, &lm);
	test::eq(ed.tabs.len(), 1);
	click_panel(&ed, { 30, 550 }, &lm);
	ed.terminal.sel_end.col++;
	open_clicked_link(&ed, &lm);
	test::eq(ed.tabs.len(), 1);
	click_panel(&ed, { 30, 550 }, &lm);
	open_clicked_link(&ed, &lm);
	test::eq(ed.active_doc().filepath, file);
	test::eq(ed.active_doc().primary_cursor().pos, 6);
	click_panel(&ed, { 30, 570 }, &lm);
	open_clicked_link(&ed, &lm);
	test::eq(ed.active_doc().primary_cursor().pos, 14);
}

fn LspDiagnostic make_diagnostic(sz line, sz col, String message)
{
	return { .range = { { line, col }, { line, col + 1 } }, .severity = ERROR, .message = message };
}

fn void check_problem(Editor* ed, int step, String path, int line)
{
	LayoutMetrics lm = TEST_LAYOUT;
	lm.terminal_rows = 2;
	step_item(ed, &ed.workspace.diagnostics, step, &lm);
	Document* doc = ed.active_doc();
	doc.uri.free(mem);
	doc.uri = get_file_uri(doc.filepath).copy(mem);
	test::eq(doc.uri, get_file_uri(path));
	test::eq(doc.get_line(doc.primary_cursor().pos), line);
}

fn void problems_are_listed_and_visited_in_order() @test => @pool()
{
	Path dir = make_test_dir("problems");
	defer (void)path::rmtree(dir);
	String one = dir.tappend("one.c3")!!;
	String two = dir.tappend("two.c3")!!;
	file::save(one, make_lines(200))!!;
	file::save(two, make_lines(200))!!;
	Editor ed;
	ed.init(dir);
	defer ed.free();
	ed.open_untitled("start");
	LayoutMetrics lm = TEST_LAYOUT;
	step_item(&ed, &ed.workspace.diagnostics, 1, &lm);
	test::eq(ed.status, "NOTHING TO GO TO");
	step_item(&ed, &ed.workspace.diagnostics, -1, &lm);

	PanelList* problems = &ed.workspace.diagnostics;
	problems.set_diagnostics(get_file_uri(two), { make_diagnostic(3, 1, "third") });
	problems.set_diagnostics(get_file_uri(one), { make_diagnostic(90, 0, "second"), make_diagnostic(10, 2, "first\nmore") });
	test::eq(problems.items.len(), 3);
	test::eq(problems.items[0].get_label(ed.workspace.root_dir), "one.c3:11:3: first");
	assert(problems.items[0].get_label(string::tformat("%s/on", ed.workspace.root_dir)).ends_with("/one.c3:11:3: first"));
	test::eq(ed.get_panel_title(PROBLEMS), "PROBLEMS (3)");

	check_problem(&ed, 1, one, 10);
	check_problem(&ed, 1, one, 90);
	check_problem(&ed, 1, two, 3);
	test::eq(problems.get_first_row(2), 1);
	check_problem(&ed, 1, one, 10);
	test::eq(problems.get_first_row(2), 0);
	check_problem(&ed, -1, two, 3);
	check_problem(&ed, -1, one, 90);
	problems.set_diagnostics(get_file_uri(one), {});
	test::eq(problems.items.len(), 1);
	check_problem(&ed, 1, two, 3);
	check_problem(&ed, 1, two, 3);

	LspDiagnostic hint = make_diagnostic(0, 0, "hint");
	hint.severity = HINT;
	LspDiagnostic warning = make_diagnostic(20, 0, "same");
	problems.set_diagnostics(get_file_uri(one), { warning, hint, warning, hint, make_diagnostic(20, 0, "other"), warning });
	test::eq(problems.items.len(), 4);
	test::eq(ed.get_panel_title(PROBLEMS), "PROBLEMS (3)");
	check_problem(&ed, 1, one, 20);
	check_problem(&ed, 1, two, 3);
	problems.set_diagnostics(get_file_uri(one), { hint });
	problems.set_diagnostics(get_file_uri(two), {});
	step_item(&ed, problems, 1, &lm);
	test::eq(ed.status, "NOTHING TO GO TO");
}

fn void the_panel_switches_what_it_shows() @test
{
	TerminalPanel panel;
	toggle_panel(&panel, PROBLEMS);
	assert(panel.is_open && panel.view == PROBLEMS);
	toggle_panel(&panel, OUTPUT);
	assert(panel.is_open && panel.view == OUTPUT);
	toggle_panel(&panel, OUTPUT);
	assert(!panel.is_open);
}

fn void the_output_is_followed_until_scrolled_up() @test
{
	const int ROWS = 5;
	LayoutMetrics lm = { .terminal_rows = ROWS, .panel_scrollbar_rect = { 980, 500, 10, 100 } };
	Editor ed;
	ed.init(".");
	defer ed.free();
	TerminalPanel* panel = &ed.terminal;
	for (int line = 0; line < 3; line++) panel.append_line("short");
	scroll_panel_to(&ed, -3, &lm);
	for (int line = 0; line < 20; line++) panel.append_line("more");
	test::eq(panel.get_first_visible_line(ROWS), 18);

	scroll_panel_to(&ed, 15, &lm);
	panel.append_line("new");
	test::eq(panel.get_first_visible_line(ROWS), 15);
	scroll_panel_to(&ed, 99, &lm);
	panel.append_line("new");
	test::eq(panel.get_first_visible_line(ROWS), 20);

	drag_panel_scrollbar(&ed, 0, &lm);
	test::eq(panel.get_first_visible_line(ROWS), 0);
	drag_panel_scrollbar(&ed, 9999, &lm);
	test::eq(panel.get_first_visible_line(ROWS), 20);
	assert(panel.follows_output);

	scroll_panel_to(&ed, 10, &lm);
	for (int line = 0; line < MAX_TERMINAL_LINES - 25; line++) panel.append_line("full");
	test::eq(panel.get_first_visible_line(ROWS), 10);
	for (int line = 0; line < 4; line++) panel.append_line("full");
	test::eq(panel.get_first_visible_line(ROWS), 6);
}
