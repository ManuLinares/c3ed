module c3ed;
import std, lsp, uri;

fn void find_references(Editor* editor)
{
	Document* doc = editor.active_doc();
	if (!sync_document(&editor.lsp, doc))
	{
		editor.show_status(NO_SERVER);
		return;
	}
	send_request(&editor.lsp, REFERENCES, (ReferenceParams){
		.text_document.uri = doc.uri,
		.position = doc.get_lsp_position(doc.primary_cursor().pos),
		.context.includeDeclaration = true
	});
}

<* The open document that the server knows as `uri`. *>
fn Document*? Editor.find_doc(&self, String uri)
{
	foreach (&tab : self.tabs)
	{
		if (tab.doc.uri == uri) return &tab.doc;
	}
	return NOT_FOUND~;
}

<* The text of a file as the editor has it or, if it is not open, as it is on disk. *>
fn String? Editor.get_text_of(&self, String uri)
{
	if (try doc = self.find_doc(uri)) return doc.table.get_text();
	return (String)file::load(tmem, uri::parse(tmem, uri).path)!;
}

fn void show_references(Editor* editor, LspLocation[] locations)
{
	if (!locations)
	{
		editor.show_status("NO REFERENCES");
		return;
	}
	PanelList* references = &editor.references;
	references.clear();
	references.first_row = 0;
	String uri;
	String[] lines;
	foreach (&location : locations)
	{
		if (location.uri != uri)
		{
			uri = location.uri;
			lines = editor.get_text_of(uri).tsplit("\n") ?? {};
		}
		sz line = location.range.start.line;
		references.add(uri, location.range, line < lines.len ? lines[line].trim() : "", INFORMATION);
	}
	references.sort();
	editor.terminal.is_open = true;
	editor.terminal.view = REFERENCES;
}

<*
 The name at `pos` with the `@`, `$` or `#` it may start with.

 @param [&in] table
*>
fn TextRange get_name_bounds(PieceTable* table, BytePos pos)
{
	const String PREFIXES = "@$#";
	if (PREFIXES.contains_char(table.char_at(pos))) pos++;
	TextRange name = get_word_bounds(table, pos);
	if (!is_word_char(table.char_at(name.start))) return { pos, pos };
	if (name.start > 0 && PREFIXES.contains_char(table.char_at(name.start - 1))) name.start--;
	return name;
}

fn void Editor.ask_new_name(&self)
{
	Document* doc = self.active_doc();
	TextRange name = get_name_bounds(&doc.table, doc.primary_cursor().pos);
	if (name.start == name.end)
	{
		self.show_status("NOTHING TO RENAME");
		return;
	}
	doc.set_cursor(name.start);
	self.modal.kind = RENAME;
	self.modal.set_old_name(doc.table.get_slice(name.start, name.end));
	self.modal.input.set_text(self.modal.old_name);
}

fn void request_rename(Editor* editor)
{
	String new_name = editor.modal.input.view().trim().tcopy();
	editor.modal.close();
	if (!new_name || new_name == editor.modal.old_name) return;
	foreach (idx, c : new_name)
	{
		bool is_prefix = idx == 0 && "@$#".contains_char(c);
		if (is_prefix || is_word_char(c)) continue;
		editor.show_status("NOT A NAME");
		return;
	}
	Document* doc = editor.active_doc();
	if (!sync_document(&editor.lsp, doc))
	{
		editor.show_status(NO_SERVER);
		return;
	}
	send_request(&editor.lsp, RENAME, (RenameParams){
		.text_document.uri = doc.uri,
		.position = doc.get_lsp_position(doc.primary_cursor().pos),
		.newName = new_name
	});
}

<* A file to change, which `doc` holds until then if it is not open. *>
struct RenamedFile
{
	Document* doc;
	bool is_open;
	TextEdit[] edits;
}

<* Loads what is not open. Fails if a place does not have the old name, so that no file is changed in part. *>
fn void? prepare_rename(Editor* editor, TextDocumentEdit[] changes, List{RenamedFile}* files)
{
	foreach (&change : changes)
	{
		String uri = change.textDocument.uri;
		sort::quicksort(change.edits, fn int (TextEdit a, TextEdit b)
		{
			if (a.range.start.line != b.range.start.line) return a.range.start.line < b.range.start.line ? -1 : 1;
			return a.range.start.character < b.range.start.character ? -1 : 1;
		});
		RenamedFile file = { .is_open = true, .edits = change.edits };
		if (try doc = editor.find_doc(uri))
		{
			file.doc = doc;
		}
		else
		{
			String path = uri::parse(tmem, uri).path!;
			char[] content = file::load(mem, path)!;
			file.is_open = false;
			file.doc = mem::tnew(Document);
			file.doc.init(path, file_specified: true, content: content);
		}
		files.push(file);
		foreach (&edit : file.edits)
		{
			BytePos start = file.doc.get_pos_from_lsp(edit.range.start);
			BytePos end = file.doc.get_pos_from_lsp(edit.range.end);
			if (file.doc.table.get_slice(start, end) != editor.modal.old_name) return NOT_FOUND~;
		}
	}
}

<* Changes the open files and saves those without other changes. Files that are not open change on disk. *>
fn void apply_rename(Editor* editor, TextDocumentEdit[] changes)
{
	if (!changes)
	{
		editor.show_status("CANNOT RENAME THIS");
		return;
	}
	List{RenamedFile} files;
	files.tinit();
	defer
	{
		foreach (&file : files)
		{
			if (!file.is_open) file.doc.free();
		}
	}
	if (catch err = prepare_rename(editor, changes, &files))
	{
		editor.show_status(err == NOT_FOUND ? "RENAME FAILED: THE CODE HAS CHANGED" : string::tformat("RENAME FAILED: %s", err));
		return;
	}

	sz places;
	foreach (&file : files)
	{
		Document* doc = file.doc;
		bool saves = !doc.is_modified;
		doc.apply_server_edits(file.edits);
		places += file.edits.len;
		if (!saves) continue;
		if (catch err = write_document(doc, doc.filepath))
		{
			editor.show_status(string::tformat("RENAME FAILED IN %s: %s", doc.filepath, err));
			return;
		}
		sync_document(&editor.lsp, doc);
		if (!file.is_open) send_did_close(&editor.lsp, doc);
	}
	request_problems(editor);
	editor.show_status(string::tformat("RENAMED %d PLACES IN %d FILES", places, files.len()));
}
