module c3ed;
import std;

const sz MAX_TERMINAL_LINES = 1000;

<* A command whose output goes to the terminal. *>
struct TerminalRun
{
	String command_line;
	Process process;
	Thread reader;
	<* The lines it printed. Closed once it ends. *>
	BufferedChannel{String}* output;
}

fn int read_terminal_output(void* arg) @private => @pool_init(mem, 64 * 1024)
{
	TerminalRun* run = arg;
	run.process.@each_line(; line)
	{
		String copy = line.copy(mem);
		if (catch run.output.push(copy)) copy.free(mem);
		gfx::wake();
	};
	run.output.close();
	gfx::wake();
	return 0;
}

struct TerminalPanel
{
	bool is_open;
	PanelView view;
	<* The one it was dragged to. A small window may show less. *>
	int height;
	List{String} lines;
	List{TerminalRun*} runs;
	<* The first line on screen, unless it follows the output. *>
	int first_row;
	bool follows_output;

	bool selecting;
	LineCol sel_start;
	LineCol sel_end;
}

fn void TerminalPanel.init(&self)
{
	*self = { .height = config::LAYOUT_METRICS.terminal_default_h, .follows_output = true };
	self.lines.init(mem, 128);
	self.runs.init(mem);
}

<* Leaves the programs that still run alone. *>
fn void TerminalPanel.free(&self)
{
	foreach (run : self.runs)
	{
		run.output.close();
		run.reader.detach();
	}
	self.runs.free();
	foreach (line : self.lines) line.free(mem);
	self.lines.free();
}

fn bool TerminalPanel.has_selection(&self)
{
	return self.sel_start.line != self.sel_end.line || self.sel_start.col != self.sel_end.col;
}

<* Where the selection starts and ends in the text, whichever way it was dragged. *>
fn LineCol[2] TerminalPanel.get_selection(&self)
{
	LineCol anchor = self.sel_start;
	LineCol head = self.sel_end;
	bool is_forward = anchor.line < head.line || (anchor.line == head.line && anchor.col <= head.col);
	return is_forward ? { anchor, head } : { head, anchor };
}

<* The first line on screen, when `rows` lines fit. *>
fn int TerminalPanel.get_first_visible_line(&self, int rows)
{
	int last_page = max(0, (int)self.lines.len() - rows);
	return self.follows_output ? last_page : min(self.first_row, last_page);
}

<*
 The line and column under `point`.

 @param [&in] lm
*>
fn LineCol TerminalPanel.get_line_col(&self, GfxPoint point, LayoutMetrics* lm)
{
	GfxPoint offset = point - lm.terminal_text;
	return {
		.line = self.get_first_visible_line(lm.terminal_rows) + offset.y / lm.line_height,
		.col = max(0, offset.x / lm.char_width)
	};
}

fn void finish_selection(TerminalPanel* terminal)
{
	if (!terminal.selecting) return;
	terminal.selecting = false;
	String text = terminal.get_selected_text();
	if (text) platform::set_clipboard(text);
}

fn void TerminalPanel.append_line(&self, String text)
{
	self.lines.push(text.copy(mem));
	if (self.lines.len() <= MAX_TERMINAL_LINES) return;
	self.lines.pop_first()!!.free(mem);
	self.first_row = max(0, self.first_row - 1);
}

<* The part of `line` that is selected, or nothing. *>
fn String TerminalPanel.get_selected_part(&self, int line)
{
	LineCol[2] selection = self.get_selection();
	if (line < selection[0].line || line > selection[1].line) return "";
	String text = self.lines[line];
	sz start = line == selection[0].line ? get_char_offset(text, selection[0].col) : 0;
	sz end = line == selection[1].line ? get_char_offset(text, selection[1].col) : text.len;
	return text[start:end - start];
}

<* Where the character number `index` of `text` starts. *>
fn sz get_char_offset(String text, int index)
{
	sz offset = 0;
	for (; index > 0 && offset < text.len; index--)
	{
		offset++;
		while (offset < text.len && conv::is_cont(text[offset])) offset++;
	}
	return offset;
}

<* The selection, in the temp allocator. *>
fn String TerminalPanel.get_selected_text(&self)
{
	LineCol[2] selection = self.get_selection();
	DString text;
	text.tinit();
	int first = max(selection[0].line, 0);
	for (int line = first; line <= min(selection[1].line, self.lines.len() - 1); line++)
	{
		if (line > first) text.append_char('\n');
		text.append(self.get_selected_part(line));
	}
	return text.str_view();
}

fn Process? spawn_reader(String[] command, SpawnOptions options = {})
{
	return process::spawn(command, options | INHERIT_ENV, in: process::DISCARD, out: process::CAPTURE, err: process::DISCARD);
}

<* What a process prints, read without locking its file. *>
struct ProcessOutput (InStream) @private
{
	Process* process;
}

fn sz? ProcessOutput.read(&self, char[] buffer) @dynamic => self.process.read_stdout(buffer.ptr, buffer.len);
fn char? ProcessOutput.read_byte(&self) @dynamic => io::read_byte_using_read(self);

<* Runs the body for each line that the process prints, until it ends, and frees it. *>
macro void Process.@each_line(&self; @body(String line))
{
	defer (void)self.destroy();
	ProcessOutput output = { self };
	char[4096] buffer;
	ReadBuffer reader;
	reader.init(&output, &buffer);
	while (true) @pool()
	{
		String? line = io::treadline(&reader);
		if (catch line) break;
		@body(line);
	};
	(void)self.join();
}

fn void run_in_terminal(TerminalPanel* terminal, String[] command) => @pool()
{
	String command_line = string::join(tmem, command, " ");
	terminal.is_open = true;
	terminal.view = OUTPUT;
	terminal.follows_output = true;
	terminal.append_line(string::tformat(">>> Running: %s", command_line));

	Process? process = spawn_reader(command, STDERR_TO_STDOUT);
	if (catch process)
	{
		terminal.append_line("Execution failed.");
		return;
	}
	TerminalRun* run = alloc::new(mem, TerminalRun);
	*run = {
		.command_line = command_line.copy(mem),
		.process = process,
		.output = channel::create_buffered{String}(mem, MAX_TERMINAL_LINES)!!
	};
	run.reader.create(&read_terminal_output, run)!!;
	terminal.runs.push(run);
}

fn void show_terminal_output(TerminalPanel* terminal) => @pool()
{
	foreach_r (idx, run : terminal.runs)
	{
		for (sz count = 0; count < MAX_TERMINAL_LINES; count++)
		{
			String? line = run.output.try_pop();
			if (catch err = line)
			{
				if (err != thread::CHANNEL_CLOSED) break;
				terminal.append_line(string::tformat(">>> Ended: %s", run.command_line));
				terminal.runs.remove_at(idx);
				run.reader.join();
				run.output.destroy();
				run.command_line.free(mem);
				alloc::free(mem, run);
				break;
			}
			terminal.append_line(line);
			line.free(mem);
		}
	}
}

<* The name of a file in some output, with a line and maybe a column, both counted from 1. *>
struct FileLink
{
	String path;
	int line;
	int col;
	<* All of it. *>
	String text;
}

<* The number that `text` starts with. *>
fn String get_leading_digits(String text)
{
	sz len = 0;
	while (len < text.len && text[len].is_digit()) len++;
	return text[:len];
}

<* The first `path:line` or `path:line:column` of an existing file in `text`. *>
fn FileLink? find_file_link(String text)
{
	foreach (colon, c : text)
	{
		if (c != ':') continue;
		String line = get_leading_digits(text[colon + 1..]);
		if (!line) continue;
		sz end = colon + 1 + line.len;
		String col;
		if (end < text.len && text[end] == ':') col = get_leading_digits(text[end + 1..]);
		if (col) end += 1 + col.len;
		for (sz start = 0; start < colon; start++)
		{
			bool is_start = start == 0 || " \t([\"'".contains_char(text[start - 1]);
			if (!is_start || !file::is_file(text[start:colon - start])) continue;
			return {
				.path = text[start:colon - start],
				.line = line.to_int()!,
				.col = col.to_int() ?? 1,
				.text = text[start:end - start]
			};
		}
	}
	return NOT_FOUND~;
}

<* Goes to the file that the clicked line of the output names, if any. *>
fn void open_clicked_link(Editor* editor, LayoutMetrics* lm)
{
	TerminalPanel* panel = &editor.terminal;
	int row = panel.sel_start.line;
	if (panel.has_selection() || row >= panel.lines.len()) return;
	FileLink? link = find_file_link(panel.lines[row]);
	if (catch link) return;
	if (!open_file(editor, link.path)) return;
	Tab* tab = editor.active_tab();
	int line = math::clamp(link.line, 1, tab.doc.get_total_lines()) - 1;
	tab.goto_pos(tab.doc.get_line_start_of_line(line) + get_char_offset(tab.doc.get_line_text(line), link.col - 1), lm);
	editor.history.has_jumped = true;
}
