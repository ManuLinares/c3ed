<* Markdown for popups, by the CommonMark rules. Tables, HTML, entities and reference links stay as written. *>
module c3ed;
import std;

enum MarkdownBlock
{
	NONE,
	PARAGRAPH,
	FENCED_CODE,
	INDENTED_CODE,
}

<* A list item or a quote, which hold other blocks. *>
struct MarkdownContainer
{
	bool is_quote;
	<* Columns its content is indented by, in the source. *>
	sz width;
	<* `-`, `+` or `*`, or what follows the number. A list has a single one. *>
	char list_type;
	int number;
	String marker;
	bool is_shown;
}

struct MarkdownReader
{
	CodeText* out;
	List{MarkdownContainer} containers;
	<* The block being read, shown once it ends. *>
	MarkdownBlock kind;
	DString block;
	bool is_after_blank;
	char fence;
	sz fence_len;
	sz fence_indent;
}

struct MarkdownInline
{
	String text;
	bool is_code;
	<* For a run of `*` or `_`, whose used characters are cut from `text`. *>
	char delimiter;
	sz run_len;
	bool can_open;
	bool can_close;
}

fn void CodeText.add_markdown(&self, String markdown) => @pool()
{
	MarkdownReader reader = { .out = self };
	reader.containers.tinit();
	reader.block.tinit();
	Splitter lines = markdown.tokenize_all("\n");
	while (try line = lines.next()) reader.read_line(line);
	reader.open(NONE, 0);
}

fn void MarkdownReader.read_line(&self, String source)
{
	String line = expand_tabs(source.trim_right("\r"));
	sz indent = count_leading(line, ' ');
	sz base = 0;
	sz depth = 0;
	foreach (&container : self.containers)
	{
		if (container.is_quote)
		{
			if (indent == line.len || indent - base > 3 || line[indent] != '>') break;
			base = skip_quote_marker(line, indent);
			indent = count_leading(line, ' ');
		}
		else
		{
			if (indent < line.len && indent - base < container.width) break;
			base += container.width;
		}
		depth++;
	}
	bool is_inside = depth == self.containers.len();

	if (self.kind == FENCED_CODE && is_inside)
	{
		String rest = line[indent..];
		sz run = count_leading(rest, self.fence);
		if (indent - base <= 3 && run >= self.fence_len && !rest[run..].trim())
		{
			self.open(NONE, depth);
			return;
		}
		self.add_code_line(line, base + math::clamp(indent - base, 0, self.fence_indent));
		return;
	}

	if (indent == line.len)
	{
		if (self.kind == INDENTED_CODE && is_inside)
		{
			self.add_code_line(line, base + 4);
			return;
		}
		self.open(NONE, depth);
		// An item can't start with a blank line.
		if (depth && !self.containers[^1].is_quote && !self.containers[^1].is_shown) self.open(NONE, depth - 1);
		self.is_after_blank = true;
		return;
	}

	while (true)
	{
		if (indent - base > 3)
		{
			if (self.kind == PARAGRAPH) break;
			if (self.kind != INDENTED_CODE || !is_inside) self.open(INDENTED_CODE, depth);
			self.add_code_line(line, base + 4);
			return;
		}

		String rest = line[indent..];
		char first = rest[0];
		sz run = count_leading(rest, first);
		String after_run = rest[run..].trim();
		bool interrupts = self.kind == PARAGRAPH && is_inside;

		if (first == '#' && run <= 6 && (run == rest.len || rest[run] == ' '))
		{
			String title = after_run.trim_right("#");
			if (title && !title.ends_with(" ")) title = after_run;
			self.open(PARAGRAPH, depth);
			self.block.append(title.trim());
			self.open(NONE, depth);
			return;
		}
		if (run >= 3 && (first == '~' || (first == '`' && !after_run.contains("`"))))
		{
			self.open(FENCED_CODE, depth);
			self.fence = first;
			self.fence_len = run;
			self.fence_indent = indent - base;
			return;
		}
		if (interrupts && (first == '=' || first == '-') && !after_run)
		{
			self.open(NONE, depth);
			return;
		}
		if (is_markdown_rule(rest))
		{
			self.open(NONE, depth);
			self.add_row();
			self.out.add("───");
			return;
		}
		if (first == '>')
		{
			self.open(NONE, depth);
			self.containers.push({ .is_quote = true });
			base = skip_quote_marker(line, indent);
		}
		else
		{
			sz marker_len = get_list_marker_len(rest);
			if (!marker_len) break;
			String content = rest[marker_len..];
			sz gap = count_leading(content, ' ');
			bool is_empty = gap == content.len;
			char list_type = rest[marker_len - 1];
			bool is_bullet = marker_len == 1;
			int number = is_bullet ? 0 : rest[:marker_len - 1].to_int(10)!!;
			if (interrupts && (is_empty || (!is_bullet && number != 1))) break;

			if (!is_inside && self.containers[depth].list_type == list_type) number = self.containers[depth].number + 1;
			self.open(NONE, depth);
			sz width = indent - base + marker_len + (is_empty || gap > 4 ? 1 : gap);
			self.containers.push({
				.width = width,
				.list_type = list_type,
				.number = number,
				.marker = is_bullet ? "•" : string::tformat("%d%c", number, list_type)
			});
			if (is_empty) return;
			line[indent:marker_len] = ' ';
			base += width;
		}
		depth++;
		is_inside = true;
		indent = count_leading(line, ' ');
		if (indent == line.len) return;
	}

	if (self.kind != PARAGRAPH) self.open(PARAGRAPH, depth);
	if (self.block.len()) self.block.append_char('\n');
	self.block.append(line[indent..]);
}

<* Shows the block read so far, leaves the containers past `depth` and starts a block. *>
fn void MarkdownReader.open(&self, MarkdownBlock kind, sz depth)
{
	String text = self.block.str_view();
	switch (self.kind)
	{
		case NONE:
			break;
		case PARAGRAPH:
			self.show_paragraph(text.trim_right());
		case FENCED_CODE:
			self.show_code(text.strip_suffix("\n"));
		case INDENTED_CODE:
			String code = text.trim_right("\n");
			self.show_code(code);
			self.is_after_blank = text.len > code.len + 1;
	}
	self.block.clear();
	self.kind = kind;
	while (self.containers.len() > depth)
	{
		MarkdownContainer* last = &self.containers[^1];
		if (!last.is_quote && !last.is_shown) self.add_row();
		self.containers.remove_last()!!;
	}
}

fn void MarkdownReader.add_code_line(&self, String line, sz start)
{
	if (start < line.len) self.block.append(line[start..]);
	self.block.append_char('\n');
}

<* Starts a line of the popup, with the markers and indentation of the containers. *>
fn void MarkdownReader.add_row(&self)
{
	if (self.out.text.len()) self.out.add(self.is_after_blank ? "\n\n" : "\n");
	self.is_after_blank = false;
	foreach (&container : self.containers)
	{
		if (container.is_quote)
		{
			self.out.add("│ ");
			continue;
		}
		if (!container.is_shown)
		{
			self.out.add(container.marker);
			self.out.add(" ");
			container.is_shown = true;
			continue;
		}
		for (sz idx = conv::utf8_codepoints(container.marker); idx >= 0; idx--) self.out.add(" ");
	}
}

fn void MarkdownReader.show_code(&self, String code)
{
	TokenType[] tokens = mem::talloc_array(TokenType, code.len);
	syntax::get_types(code, tokens);
	Splitter lines = code.tokenize_all("\n");
	while (try line = lines.next())
	{
		self.add_row();
		self.out.add_tokens(line, tokens[line.ptr - code.ptr:line.len]);
	}
}

fn void MarkdownReader.show_paragraph(&self, String text)
{
	List{MarkdownInline} inlines;
	inlines.tinit();
	List{sz} brackets;
	brackets.tinit();
	sz plain_start = 0;
	sz pos = 0;
	while (pos < text.len)
	{
		String rest = text[pos..];
		sz run = count_leading(rest, rest[0]);
		// What is shown for the `len` bytes at `pos`.
		MarkdownInline shown;
		sz len = 0;
		switch (rest[0])
		{
			case '\\':
				if (rest.len < 2 || (rest[1] != '\n' && !rest[1].is_punct())) break;
				shown.text = rest[1:1];
				len = 2;
			case '`':
				len = run;
				shown.text = rest[:run];
				sz? end = find_backticks(rest, run);
				if (catch end) break;
				String code = rest[run..end - 1].treplace("\n", " ");
				if (code.len > 2 && code[0] == ' ' && code[^1] == ' ' && code.trim()) code = code[1..^2];
				shown = { .text = code, .is_code = true };
				len = end + run;
			case '*':
			case '_':
				shown = get_emphasis(text, pos, run);
				len = run;
			case '<':
				len = get_autolink_len(rest) ?? 0;
				if (len) shown.text = rest[1:len - 2];
			case '!':
				if (!rest.starts_with("![")) break;
				len = 2;
				shown.text = rest[:2];
			case '[':
				len = 1;
				shown.text = rest[:1];
			case ']':
				if (!brackets.len()) break;
				sz opening = brackets.pop()!!;
				len = get_link_target_len(rest[1..]) ?? 0;
				if (!len) break;
				len++;
				if (inlines[opening].text == "[") brackets.clear();
				inlines[opening].text = "";
		}
		if (!len)
		{
			pos++;
			continue;
		}
		if (pos > plain_start) inlines.push({ .text = text[plain_start..pos - 1] });
		if (rest[0] == '[' || rest[0] == '!') brackets.push(inlines.len());
		inlines.push(shown);
		pos += len;
		plain_start = pos;
	}
	inlines.push({ .text = text[plain_start..] });
	use_emphasis(inlines.array_view());

	self.add_row();
	foreach (&item : inlines)
	{
		if (item.is_code)
		{
			self.out.add_code(item.text);
			continue;
		}
		String[] lines = item.text.tsplit("\n");
		foreach (line_index, line : lines)
		{
			if (line_index) self.add_row();
			bool is_row_end = line_index < lines.len - 1;
			self.out.add(is_row_end ? line.trim_right(" ") : line);
		}
	}
}

<* Cuts the `*` and `_` that mark emphasis. The others are text. *>
fn void use_emphasis(MarkdownInline[] inlines) @local
{
	foreach (closer_index, &closer : inlines)
	{
		if (!closer.can_close) continue;
		sz index = closer_index - 1;
		while (index >= 0 && closer.text)
		{
			MarkdownInline* opener = &inlines[index];
			bool is_match = opener.can_open && opener.delimiter == closer.delimiter && opener.text;
			if (is_match && (opener.can_close || closer.can_open))
			{
				is_match = (opener.run_len + closer.run_len) % 3 != 0 || opener.run_len % 3 == 0;
			}
			if (!is_match)
			{
				index--;
				continue;
			}
			sz used = min(opener.text.len, closer.text.len, 2);
			opener.text = opener.text[used..];
			closer.text = closer.text[used..];
			foreach (&between : inlines[index + 1..closer_index - 1])
			{
				between.can_open = false;
				between.can_close = false;
			}
		}
	}
}

fn MarkdownInline get_emphasis(String text, sz pos, sz run) @local
{
	char before = pos > 0 ? text[pos - 1] : ' ';
	char after = pos + run < text.len ? text[pos + run] : ' ';
	bool opens = !after.is_space()
		&& (!after.is_punct() || before.is_space() || before.is_punct());
	bool closes = !before.is_space()
		&& (!before.is_punct() || after.is_space() || after.is_punct());
	bool is_star = text[pos] == '*';
	return {
		.text = text[pos:run],
		.delimiter = text[pos],
		.run_len = run,
		.can_open = opens && (is_star || !closes || before.is_punct()),
		.can_close = closes && (is_star || !opens || after.is_punct())
	};
}

<* Where the code span opened by the first `run` backticks of `text` ends. *>
fn sz? find_backticks(String text, sz run) @local
{
	sz pos = run;
	while (pos < text.len)
	{
		pos = text.index_of_char_from('`', pos)!;
		sz len = count_leading(text[pos..], '`');
		if (len == run) return pos;
		pos += len;
	}
	return NOT_FOUND~;
}

<* Length of a link such as `<https://c3-lang.org>` or `<name@host>`. *>
fn sz? get_autolink_len(String text) @local
{
	sz end = text.index_of_char('>')!;
	String target = text[1:end - 1];
	if (try target.index_of_chars(" \n<")) return NOT_FOUND~;
	if (target.contains("@") && !target.contains(":")) return end + 1;
	String scheme = target[:target.index_of_char(':')!];
	if (scheme.len < 2 || scheme.len > 32 || !scheme[0].is_alpha()) return NOT_FOUND~;
	foreach (letter : scheme)
	{
		if (!letter.is_alnum() && letter != '+' && letter != '.' && letter != '-') return NOT_FOUND~;
	}
	return end + 1;
}

<* Length of the `(target "title")` of a link. *>
fn sz? get_link_target_len(String text) @local
{
	if (!text.starts_with("(")) return NOT_FOUND~;
	sz pos = 1;
	while (pos < text.len && text[pos].is_space()) pos++;
	if (pos < text.len && text[pos] == '<')
	{
		pos = text.index_of_char_from('>', pos)! + 1;
	}
	else
	{
		sz nesting = 0;
		for (; pos < text.len && !text[pos].is_space(); pos++)
		{
			switch (text[pos])
			{
				case '\\': pos++;
				case '(': nesting++;
				case ')': nesting--;
			}
			if (nesting < 0) break;
		}
	}
	sz target_end = pos;
	while (pos < text.len && text[pos].is_space()) pos++;
	if (pos >= text.len) return NOT_FOUND~;
	if (pos > target_end && (text[pos] == '"' || text[pos] == '\'' || text[pos] == '('))
	{
		pos = text.index_of_char_from(text[pos] == '(' ? ')' : text[pos], pos + 1)! + 1;
		while (pos < text.len && text[pos].is_space()) pos++;
	}
	if (pos >= text.len || text[pos] != ')') return NOT_FOUND~;
	return pos + 1;
}

<* Length of a marker such as `-` or `12.`, or 0. *>
fn sz get_list_marker_len(String text) @local
{
	sz len = 0;
	while (len < text.len && text[len].is_digit()) len++;
	if (len > 9 || len == text.len) return 0;
	switch (text[len])
	{
		case '.':
		case ')':
			if (!len) return 0;
		case '-':
		case '+':
		case '*':
			if (len) return 0;
		default:
			return 0;
	}
	len++;
	return len == text.len || text[len] == ' ' ? len : 0;
}

<* If `text` is a line across, such as `---` or `* * *`. *>
fn bool is_markdown_rule(String text) @local
{
	if (text[0] != '-' && text[0] != '*' && text[0] != '_') return false;
	sz count = 0;
	foreach (letter : text)
	{
		if (letter != text[0] && letter != ' ') return false;
		if (letter == text[0]) count++;
	}
	return count >= 3;
}

<*
 Blanks the `>` at `pos` and returns where the content starts.

 @require pos >= 0 && pos < line.len
*>
fn sz skip_quote_marker(String line, sz pos) @local
{
	line[pos] = ' ';
	return pos + 1 < line.len && line[pos + 1] == ' ' ? pos + 2 : pos + 1;
}

fn sz count_leading(String text, char letter) @local
{
	sz count = 0;
	while (count < text.len && text[count] == letter) count++;
	return count;
}

<* A copy of `line` with its tabs as spaces, up to the next multiple of 4 columns. *>
fn String expand_tabs(String line) @local
{
	DString out;
	out.tinit();
	foreach (letter : line)
	{
		if (letter != '\t')
		{
			out.append_char(letter);
			continue;
		}
		do
		{
			out.append_char(' ');
		}
		while (out.len() % 4);
	}
	return out.str_view();
}
