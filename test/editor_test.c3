module c3ed;
import std;

fn void terminal_selection_keeps_its_columns() @test
{
	TerminalPanel panel;
	panel.init();
	defer panel.free();
	panel.append_line("0123456789");
	panel.append_line("éßcdefghij");
	panel.sel_start = { 0, 7 };
	panel.sel_end = { 1, 2 };
	test::eq(panel.get_selected_text(), "789\néß");
}

fn void words_are_suggested_once() @test => @pool()
{
	Autocomplete autocomplete;
	autocomplete.init();
	defer autocomplete.free();
	PieceTable table;
	table.init(mem, "app apple\napple_pie(x, apple);".copy(mem));
	defer table.free();
	autocomplete.add_words(&table, 0, 3);
	test::eq(autocomplete.list.items.len(), 2);
	test::eq(autocomplete.list.items[0].label, "apple");
	test::eq(autocomplete.list.items[1].label, "apple_pie");
	autocomplete.narrow(0, "apple_");
	test::eq(autocomplete.list.items.len(), 1);
	test::eq(autocomplete.list.items[0].label, "apple_pie");
}

fn void closer_matches_rank_higher() @test
{
	test::eq(get_match_rank("printf", "printf"), 3);
	test::eq(get_match_rank("printfn", "printf"), 2);
	test::eq(get_match_rank("PRINTF_SIZE", "printf"), 1);
	test::eq(get_match_rank("fprintf", "printf"), 0);
}

fn void snippets_expand_with_their_stops() @test => @pool()
{
	List{SnippetStop} stops;
	stops.tinit();
	test::eq(expand_snippet("pool()\n{\n\t$0\n};", "\t", &stops), "pool()\n\t{\n\t\t\n\t};");
	test::eq(stops.len(), 1);
	test::eq(stops[0].start, 12);
	stops.clear();
	test::eq(expand_snippet("$0f(${2:\\$b}, ${1:a\\}})", "", &stops), "f($b, a})");
	test::eq(stops.len(), 3);
	test::eq(stops[0].start, 6);
	test::eq(stops[0].len, 2);
	test::eq(stops[1].start, 2);
	test::eq(stops[2].number, 0);
}

fn void popup_text_has_no_tabs() @test => @pool()
{
	CodeText text;
	text.tinit();
	text.add_line("one\ttwo");
	text.add_line("");
	text.add_code("\tint");
	test::eq(text.text.str_view(), "one    two\n    int");
	test::eq(text.tokens.len(), text.text.len());
	test::eq(text.tokens[^1].ordinal, TokenType.TYPE.ordinal);
}

fn void questions_are_answered_with_the_arrows() @test
{
	ModalState modal;
	modal.ask(CONFIRM_CLOSE_TAB, YES);
	const HoverTarget[*] NEXT = { NO, CANCEL, YES };
	foreach (button : NEXT)
	{
		modal.move_choice(1);
		test::eq(modal.choice.ordinal, button.ordinal);
	}
	modal.move_choice(-1);
	test::eq(modal.choice.ordinal, HoverTarget.CANCEL.ordinal);
	modal.ask(CONFIRM_DISK_RELOAD, NONE);
	modal.move_choice(1);
	test::eq(modal.choice.ordinal, HoverTarget.YES.ordinal);
	modal.ask(CONFIRM_DISK_RELOAD, NONE);
	modal.move_choice(-1);
	test::eq(modal.choice.ordinal, HoverTarget.CANCEL.ordinal);
}

struct MarkdownCase
{
	String source;
	String shown;
}

const MarkdownCase[*] MARKDOWN_CASES = {
	{ "First \"quoted\" line.\n\n Second line.", "First \"quoted\" line.\n\nSecond line." },
	{ "one\n        two\n\tthree", "one\ntwo\nthree" },
	{ "one\n\n\tint size;\n\n\t  int next;\n\ntwo", "one\n\nint size;\n\n  int next;\n\ntwo" },
	{ "```c3\nint size;\n\n\tint next;\n```\nmodule `app`", "int size;\n\n    int next;\nmodule app" },
	{ "~~~\n```\n~~~", "```" },
	{ "Text:\n * one\n   more\n   * nested\n * two", "Text:\n• one\n  more\n  • nested\n• two" },
	{ "Text:\n\t* not a list", "Text:\n* not a list" },
	{ "10. ten\n\n    more\n11. eleven", "10. ten\n\n    more\n11. eleven" },
	{ "1. one\n1. two\n\n1. three\n1) other", "1. one\n2. two\n\n3. three\n1) other" },
	{ "one\\ \ntwo\\\nthree  \nfour", "one\\\ntwo\nthree\nfour" },
	{ "in\n2020. no list", "in\n2020. no list" },
	{ "- - deep\n-\n- last", "• • deep\n• \n• last" },
	{ "-\n\n  text", "• \n\ntext" },
	{ "> quote\nlazy\n\nout", "│ quote\n│ lazy\n\nout" },
	{ "## Title ##\ntext\n---\n***", "Title\ntext\n───" },
	{ "**bold** *it* _it_ ***both*** snake_case_name", "bold it it both snake_case_name" },
	{ "a * b * c, 2*3, *open, \\*kept\\*", "a * b * c, 2*3, *open, *kept*" },
	{ "``a ` b`` ` *x* ` `open", "a ` b *x* `open" },
	{ "[c3ls](https://c3-lang.org \"title\"), <https://c3-lang.org>, [&in], a[1](", "c3ls, https://c3-lang.org, [&in], a[1](" },
	{ "", "" },
	{ "\n \n", "" },
};

fn void markdown_follows_commonmark() @test => @pool()
{
	foreach (markdown_case : MARKDOWN_CASES)
	{
		CodeText text;
		text.tinit();
		text.add_markdown(markdown_case.source);
		test::eq(text.text.str_view(), markdown_case.shown);
		test::eq(text.tokens.len(), text.text.len());
	}
}

fn void inputs_hold_long_paths() @test
{
	TextInputWidget input;
	input.buffer.init(mem);
	defer input.buffer.free();
	DString folders;
	folders.tinit();
	folders.append_repeat("/folder", 100);
	String path = folders.str_view();
	input.set_text(path);
	input.insert("/né.c3");
	test::eq(input.view().len, path.len + 7);
	for (int step = 0; step < 4; step++) input.backspace();
	test::eq(input.view()[path.len..], "/n");
	input.delete_word_left();
	input.cursor_pos = 0;
	input.delete();
	test::eq(input.view().len, path.len);
}

fn void grep_shows_whole_characters() @test => @pool()
{
	test::eq(get_char_offset("aéb", 2), 3);
	test::eq(get_char_offset("aé", 5), 3);
	assert(fuzzy_match("workspace.c3", "wsc3"));
	assert(!fuzzy_match("workspace.c3", "c3w"));
	assert(fuzzy_match("año.c3", "ñ3"));
	assert(!fuzzy_match("Ãa©", "é"));
}

fn void git_marks_reach_the_end_of_a_long_diff() @test => @pool()
{
	Path dir = path::temp_directory(tmem)!!.tappend(string::tformat("c3ed_git_%d", time::now()))!!;
	path::mkdir(dir)!!;
	defer (void)path::rmtree(dir);
	String filepath = dir.tappend("long.txt")!!;
	DString text;
	text.tinit();
	for (int line = 0; line < 3000; line++) text.appendf("line %d\n", line);
	file::save(filepath, text.str_view())!!;
	String root = dir;
	process::run({ "git", "-C", root, "init", "-q" }, INHERIT_ENV)!!;
	process::run({ "git", "-C", root, "add", "." }, INHERIT_ENV)!!;
	file::save(filepath, text.str_view().treplace("line", "changed line"))!!;

	Path old_dir = path::cwd(tmem)!!;
	path::chdir(dir)!!;
	defer path::chdir(old_dir)!!;
	GitDiffStore git;
	git.init();
	defer git.hunks.free();
	update_git_marks(&git, filepath);
	test::eq(git.hunks.len(), 1);
	text.append("last\n");
	text.insert_at(0, "first\n");
	file::save(filepath, text.str_view())!!;
	update_git_marks(&git, filepath);
	test::eq(git.get_status(0), GitLineStatus.ADDED);
	test::eq(git.get_status(3001), GitLineStatus.ADDED);
	DString every_other;
	every_other.tinit();
	for (int line = 0; line < 3000; line++) every_other.appendf("%s %d\n", line % 2 ? "line" : "changed", line);
	file::save(filepath, every_other.str_view())!!;
	update_git_marks(&git, filepath);
	test::eq(git.hunks.len(), 1500);
	test::eq(git.get_status(2998), GitLineStatus.MODIFIED);
}

fn void minimap_box_follows_the_mouse() @test => @pool()
{
	const int TOP = 32;
	LayoutMetrics lm = {
		.tab_bar_height = TOP,
		.visible_lines = 30,
		.minimap_rect = { 900, TOP, 68, 700 },
		.scrollbar_rect = { 970, TOP, 10, 700 }
	};
	sz[*] line_counts = { 10, 30, 31, 200, 350, 5000 };
	foreach (line_count : line_counts)
	{
		DString text;
		text.tinit();
		text.append_repeat('\n', line_count - 1);
		Tab tab;
		tab.doc.init("test.c3", content: text.copy_str(mem));
		defer tab.doc.free();
		int travel = max(0, min(700, (int)line_count * 2) - 60);
		for (int offset = 0; offset <= travel; offset += 7)
		{
			tab.drag_minimap(TOP + offset, &lm);
			int missed = tab.get_minimap_view(&lm).y - TOP - offset;
			assert(math::abs(missed) <= 1, "%d lines, %d: missed by %d", line_count, offset, missed);
		}
		tab.drag_minimap(TOP + travel + 50, &lm);
		test::eq(tab.scroll_line, max(0, line_count - 30));
		tab.drag_minimap(0, &lm);
		test::eq(tab.scroll_line, 0);
	}
}

fn void wait_for_runs(TerminalPanel* terminal)
{
	while (terminal.runs.len())
	{
		show_terminal_output(terminal);
		thread::sleep(time::ms(5));
	}
}

fn void long_output_reaches_the_terminal() @test => @pool()
{
	TerminalPanel panel;
	panel.init();
	defer panel.free();
	run_in_terminal(&panel, { "seq", "100000" });
	wait_for_runs(&panel);
	test::eq(panel.lines.len(), MAX_TERMINAL_LINES);
	test::eq(panel.lines[^2], "100000");
	run_in_terminal(&panel, { "cat" });
	wait_for_runs(&panel);
	test::eq(panel.lines[^1], ">>> Ended: cat");
	run_in_terminal(&panel, { "c3ed-no-such-program" });
	test::eq(panel.lines[^1], "Execution failed.");
}

fn void every_file_changed_on_disk_is_asked_about() @test => @pool()
{
	Path dir = path::temp_directory(tmem)!!.tappend(string::tformat("c3ed_disk_%d", time::now()))!!;
	path::mkdir(dir)!!;
	defer (void)path::rmtree(dir);
	Editor ed;
	ed.init(dir);
	defer ed.free();
	for (int number = 0; number < 2; number++)
	{
		String filepath = dir.tappend(string::tformat("%d.txt", number))!!;
		file::save(filepath, "disk")!!;
		assert(open_file(&ed, filepath));
		ed.active_doc().insert_text("mine ");
		ed.active_doc().last_disk_mtime = (Time)1;
	}
	ed.pending_close_tab_index = 0;

	for (int number = 0; number < 2; number++)
	{
		poll_disk_changes(&ed, config::TIMING.file_watcher_interval);
		test::eq(ed.modal.kind, ModalKind.CONFIRM_DISK_RELOAD);
		test::eq(ed.pending_reload_tab_index, number);
		test::eq(ed.pending_close_tab_index, -1);
		answer_question(&ed, YES);
		test::eq(ed.tabs[number].doc.table.get_text(), "disk");
	}
	poll_disk_changes(&ed, config::TIMING.file_watcher_interval);
	test::eq(ed.modal.kind, ModalKind.NONE);
}

fn void scrollbar_thumb_stays_in_its_track() @test
{
	LayoutMetrics lm = { .visible_lines = 30, .scrollbar_rect = { 970, 32, 10, 700 } };
	Tab tab;
	tab.doc.init("test.c3", content: "\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n".copy(mem));
	defer tab.doc.free();
	tab.scroll_line = tab.doc.get_total_lines() - 1;
	IntRect thumb = tab.get_scrollbar_thumb(&lm);
	test::eq(thumb.y + thumb.height, 732);
}

fn void suggestions_page_and_keep_their_documentation() @test
{
	Autocomplete autocomplete;
	autocomplete.init();
	defer autocomplete.free();
	for (int idx = 0; idx < 20; idx++) autocomplete.add({ .label = string::tformat("item%d", idx), .detail = "int" });
	autocomplete.list.move_page(1);
	test::eq(autocomplete.list.get_selected().label, "item8");
	autocomplete.list.move_page(1);
	autocomplete.list.move_page(1);
	test::eq(autocomplete.list.get_selected().label, "item19");
	autocomplete.list.move_page(-1);
	test::eq(autocomplete.list.get_selected().label, "item11");

	autocomplete.list.get_selected().resolve_id = 7;
	autocomplete.set_info(7, "Adds *things*.");
	test::eq(autocomplete.list.get_selected().info.text, "Adds things.");
	assert(autocomplete.list.get_selected().is_resolved);
}

fn void terminal_shows_output_without_waiting() @test @feat(!WIN32)
{
	TerminalPanel terminal;
	terminal.init();
	defer terminal.free();
	run_in_terminal(&terminal, { "sh", "-c", "sleep 0.2; echo one; echo; echo two >&2" });
	test::eq(terminal.runs.len(), 1);
	test::eq(terminal.lines.len(), 1);
	wait_for_runs(&terminal);
	test::eq(terminal.lines.len(), 5);
	test::eq(terminal.lines[1], "one");
	test::eq(terminal.lines[2], "");
	test::eq(terminal.lines[3], "two");
	assert(terminal.lines[4].starts_with(">>> Ended: "));
}

fn void definition_waits_for_no_dialog() @test => @pool()
{
	Path dir = path::temp_directory(tmem)!!.tappend(string::tformat("c3ed_definition_%d", time::now()))!!;
	path::mkdir(dir)!!;
	defer (void)path::rmtree(dir);
	String other = dir.tappend("other.c3")!!;
	String target = dir.tappend("mine.c3")!!;
	file::save(other, "other")!!;
	String answer = string::tformat(`{"jsonrpc":"2.0","id":7,"result":[{"uri":"%s","range":{"start":{"line":0,"character":0},"end":{"line":0,"character":0}}}]}`, get_file_uri(other));
	LayoutMetrics lm = { .visible_lines = 30, .visible_cols = 80 };
	Editor ed;
	ed.init(dir);
	defer ed.free();
	ed.open_untitled();
	ed.active_doc().insert_text("mine");

	request_close_tab(&ed, 0);
	answer_question(&ed, YES);
	ed.lsp.pending[LspRequest.DEFINITION.ordinal] = 7;
	handle_lsp_message(&ed, answer, &lm);
	test::eq(ed.tabs.len(), 1);
	ed.modal.input.set_text(target);
	finish_save_as(&ed);
	test::eq((String)file::load(tmem, target)!!, "mine");

	ed.lsp.pending[LspRequest.DEFINITION.ordinal] = 7;
	handle_lsp_message(&ed, answer, &lm);
	test::eq(ed.active_doc().table.get_text(), "other");
}

fn void a_full_disk_is_no_successful_save() @test @feat(LINUX) => @pool()
{
	Editor ed;
	ed.init(".");
	defer ed.free();
	ed.open_untitled();
	ed.active_doc().insert_text("mine");
	assert(!save_document(&ed, ed.active_doc(), "/dev/full"));
	assert(ed.active_doc().is_modified);
	test::eq(ed.status, "SAVE FAILED: io::OUT_OF_SPACE");
}

fn void every_shortcut_is_listed_found_and_run() @test => @pool()
{
	LayoutMetrics lm = { .visible_lines = 20, .visible_cols = 80 };
	Editor ed;
	ed.init(".");
	defer ed.free();
	ed.open_untitled();
	dispatch_command(&ed, SHOW_SHORTCUTS, &lm);
	test::eq(ed.modal.picker.items.len(), EditorCommand::len - 1);
	foreach (&item : ed.modal.picker.items) assert(item.label && item.keys, "%s", item.command);

	test::eq(config::get_shortcut_text(OPEN_QUICK_OPEN), "Ctrl+O, Ctrl+P");
	test::eq(config::get_shortcut_text(GO_BACK), "Ctrl+Alt+-, Alt+Left");
	test::eq(config::get_shortcut_text(TAB_9), "Alt+9");
	test::eq(config::resolve_key_command(P, { .ctrl, .shift }), EditorCommand.SHOW_SHORTCUTS);
	test::eq(config::get_shortcut_text(RUN_THIS_FILE), "Ctrl+F5");

	ed.modal.input.set_text("ctrl+shift+k");
	ed.modal.update_shortcut_results();
	test::eq(ed.modal.picker.items[0].command, EditorCommand.DELETE_LINE);
	ed.modal.input.set_text("New tab");
	ed.modal.update_shortcut_results();
	open_picked_item(&ed, &lm);
	test::eq(ed.tabs.len(), 2);
	test::eq(ed.modal.kind, ModalKind.NONE);
}

fn void control_shift_up_and_down_extend_a_selection_or_add_cursors() @test => @pool()
{
	const KeyModifiers MODS = { .ctrl, .shift };
	LayoutMetrics lm = { .visible_lines = 20, .visible_cols = 80 };
	Editor ed;
	ed.init(".");
	defer ed.free();
	ed.open_untitled("one two\nsix ten\nend\n");
	Document* doc = ed.active_doc();
	ed.modifiers = MODS;
	doc.select(0, 3);
	dispatch_command(&ed, config::resolve_key_command(DOWN, MODS), &lm);
	test::eq(doc.table.get_slice(doc.primary_cursor().sel_start(), doc.primary_cursor().sel_end()), "one two\nsix");
	dispatch_command(&ed, config::resolve_key_command(UP, MODS), &lm);
	test::eq(doc.table.get_slice(doc.primary_cursor().sel_start(), doc.primary_cursor().sel_end()), "one");
	test::eq(doc.cursors.len(), 1);

	doc.set_cursor(0);
	dispatch_command(&ed, config::resolve_key_command(DOWN, MODS), &lm);
	test::eq(doc.cursors.len(), 2);
	assert(!doc.has_selection());
}
