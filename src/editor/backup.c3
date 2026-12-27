module c3ed;
import std, libc;

const String LOCK_NAME @private = "lock";

<* Copies of the unsaved documents, which outlive the editor if it crashes. *>
struct BackupStore
{
	<* Empty if another editor has the same folder open, which keeps the copies then. *>
	String dir;
	<* Locked while the editor runs. *>
	File lock;
}

extern fn CInt flock(Fd file, CInt operation) @private @feat(!WIN32);
extern fn CFile _wfsopen(WString path, WString mode, CInt sharing) @private @feat(WIN32);

<* Creates a file that no other process can lock until this one ends. *>
fn File? lock_file(String path) @private
{
	$if $feat(WIN32):
		const CInt DENY_ALL = 0x10;
		CFile opened = _wfsopen(path.to_temp_wstring()!, "wN".to_temp_wstring()!, DENY_ALL);
		if (!opened) return io::BUSY~;
		return { .file = opened };
	$else
		const CInt LOCK_EX = 2;
		const CInt LOCK_NB = 4;
		File file = file::open(path, "we")!;
		if (!flock(file.fd(), LOCK_EX | LOCK_NB)) return file;
		(void)file.close();
		return io::BUSY~;
	$endif
}

fn void? BackupStore.open(&self, String dir)
{
	(void)path::mkdir(dir, recursive: true, permissions: USER_ONLY);
	self.lock = lock_file(string::tformat("%s/%s", dir, LOCK_NAME))!;
	self.dir = dir.copy(mem);
}

fn void BackupStore.free(&self)
{
	if (!self.dir) return;
	(void)self.lock.close();
	self.dir.free(mem);
	*self = {};
}

<*
 Writes the document to a new file and then deletes the older copy, so there is always a whole one. The first line
 has the length of the text, when the file of the document changed last, if it has one, and its name.

 @param [&in] backups
 @param [&inout] doc
*>
fn void? write_backup(BackupStore* backups, Document* doc) => @pool()
{
	String path;
	for (int number = 1; !path || file::exists(path); number++) path = string::tformat("%s/%d", backups.dir, number);
	String text = doc.table.get_text();
	defer catch (void)file::delete(path);
	File file = file::open(path, "wb")!;
	defer (void)file.close();
	io::fprintf(&file, "%d %d %s %s\n", text.len, (long)doc.last_disk_mtime, doc.is_file_specified, doc.filepath)!;
	io::write_all(&file, text)!;
	os::native_fflush(file.file)!;
	doc.discard_backup();
	doc.backup_path = path.copy(mem);
}

fn void Document.discard_backup(&self)
{
	self.backup_due = 0;
	if (!self.backup_path) return;
	(void)file::delete(self.backup_path);
	self.backup_path.free(mem);
	self.backup_path = {};
}

<* Writes the documents that stopped changing a moment ago and drops the copies of the saved ones. *>
fn void update_backups(Editor* editor)
{
	foreach (&tab : editor.tabs)
	{
		Document* doc = &tab.doc;
		if (!doc.is_modified)
		{
			doc.discard_backup();
			continue;
		}
		if (!doc.backup_due || platform::get_time() < doc.backup_due) continue;
		doc.backup_due = 0;
		if (!editor.backups.dir) continue;
		if (catch err = write_backup(&editor.backups, doc)) editor.show_status(string::tformat("BACKUP FAILED: %s", err));
	}
}

<*
 Opens the document of a backup with its unsaved text.

 @return "False if there was nothing unsaved in it"
*>
fn bool? restore_backup(Editor* editor, String backup_path) @private
{
	String content = (String)file::load(tmem, backup_path)!;
	sz header_end = content.index_of_char('\n')!;
	String[] header = content[:header_end].tsplit(" ", 4);
	String text = content[header_end + 1..];
	if (header.len < 4 || header[0].to_long()! != text.len) return io::UNEXPECTED_EOF~;

	bool has_file = header[2] == "true" && open_file(editor, header[3]);
	if (!has_file) editor.open_untitled();
	Document* doc = editor.active_doc();
	doc.backup_path = backup_path.copy(mem);
	if (doc.table.get_text() == text) return false;
	doc.@transaction()
	{
		doc.edit(0, doc.table.len(), text);
	};
	doc.backup_due = 0;
	// If the file has changed since, the next check of the disk asks which text to keep.
	if (has_file) doc.last_disk_mtime = (Time)header[1].to_long()!;
	return true;
}

fn void restore_backups(Editor* editor) => @pool()
{
	if (!editor.backups.dir) return;
	int count;
	foreach (name : path::ls(tmem, (Path)editor.backups.dir) ?? (PathList){})
	{
		if (name == LOCK_NAME) continue;
		if (restore_backup(editor, string::tformat("%s/%s", editor.backups.dir, name)) ?? false) count++;
	}
	if (count) editor.show_status(string::tformat("RESTORED %d UNSAVED FILES", count));
}
