module c3ed;
import std, libc;

<* `path` with a `~` at its start as the home folder. *>
fn String resolve_path_string(String path)
{
	if (path == "~" || path.starts_with("~/") || path.starts_with("~\\"))
	{
		if (try home = path::home_directory(tmem)) return string::tformat("%s%s", home, path[1..]);
	}
	return path;
}

extern fn CInt fsync(Fd file) @private @feat(!WIN32);

fn int close_flushed(void* arg) @private @feat(!WIN32)
{
	File file = { .file = arg };
	fsync(file.fd());
	(void)file.close();
	return 0;
}

<* Writes `text` to a file. Another thread waits for the disk, which may take seconds. *>
fn void? write_file(String path, String text)
{
	File file = file::open(path, "wb")!;
	defer catch (void)file.close();
	io::write_all(&file, text)!;
	os::native_fflush(file.file)!;
	$if $feat(WIN32):
		file.close()!;
	$else
		Thread flusher;
		flusher.create(&close_flushed, file.file)!;
		flusher.detach();
	$endif
}

enum GitLineStatus : char
{
	NONE,
	ADDED,
	MODIFIED,
	DELETED
}

struct GitHunk
{
	int line_start;
	int line_count;
	GitLineStatus status;
}

struct GitDiffStore
{
	List{GitHunk} hunks;
}

fn void GitDiffStore.init(&self) => self.hunks.init(mem, 16);

fn GitLineStatus GitDiffStore.get_status(&self, int line)
{
	foreach (&hunk : self.hunks)
	{
		if (line >= hunk.line_start && line < hunk.line_start + hunk.line_count) return hunk.status;
	}
	return NONE;
}

struct HunkRange @local
{
	int start;
	int count;
}

<* Reads the `-12,3` or `+12` of a hunk header. *>
fn HunkRange? parse_hunk_range(String text) @local
{
	String[] numbers = text[1..].tsplit(",");
	return { numbers[0].to_int()!, numbers.len > 1 ? numbers[1].to_int()! : 1 };
}

<* Adds what a header such as `@@ -12,3 +12 @@` says. *>
fn void GitDiffStore.add_hunk(&self, String header)
{
	String[] parts = header.tsplit(" ");
	if (parts.len < 4) return;
	HunkRange? old = parse_hunk_range(parts[1]);
	HunkRange? new = parse_hunk_range(parts[2]);
	if (catch old) return;
	if (catch new) return;
	GitLineStatus status = !new.count ? DELETED : old.count ? MODIFIED : ADDED;
	self.hunks.push({ max(0, new.start - 1), max(1, new.count), status });
}

fn void update_git_marks(GitDiffStore* store, String filepath) => @pool()
{
	$if !env::WIN32:
		store.hunks.clear();
		if (!config::settings.show_git_gutter || !file::exists(filepath) || is_binary_file(filepath)) return;

		Process? git = spawn_reader({ "git", "--no-pager", "diff", "--no-color", "-U0", "--", filepath });
		if (catch git) return;
		git.@each_line(; line)
		{
			if (line.starts_with("@@ -")) store.add_hunk(line);
		};
	$endif
}

const sz MAX_WORKSPACE_FILES = 5000;
const int MAX_WORKSPACE_DEPTH = 8;

struct Workspace
{
	String root_dir;
	List{String} files;
	bool files_valid;
	PanelList diagnostics;
	<* Seconds since the open files were last compared with the disk. *>
	float watch_timer;
}

fn void Workspace.init(&self, String root_dir)
{
	*self = { .root_dir = root_dir.copy(mem) };
	self.files.init(mem, 512);
	self.diagnostics.init();
}

fn void Workspace.free(&self)
{
	self.root_dir.free(mem);
	self.invalidate_files();
	self.files.free();
	self.diagnostics.free();
}

fn void Workspace.invalidate_files(&self)
{
	foreach (filepath : self.files) filepath.free(mem);
	self.files.clear();
	self.files_valid = false;
}

fn void refresh_files(Workspace* workspace) => @pool()
{
	workspace.invalidate_files();
	add_files(workspace, (Path)workspace.root_dir);
	workspace.files_valid = true;
}

fn void ensure_files(Workspace* workspace)
{
	if (!workspace.files_valid) refresh_files(workspace);
}

<*
 Reloads the files that changed on disk, after asking if there are unsaved changes.

 @param [&inout] editor
*>
fn void poll_disk_changes(Editor* editor, float dt)
{
	editor.workspace.watch_timer += dt;
	if (editor.workspace.watch_timer < config::TIMING.file_watcher_interval) return;
	editor.workspace.watch_timer = 0;

	foreach (int idx, &tab : editor.tabs)
	{
		Document* doc = &tab.doc;
		if (!doc.is_file_specified) continue;
		Time? changed_at = file::last_modified(doc.filepath);
		if (catch changed_at) continue;
		bool is_changed = doc.last_disk_mtime && changed_at > doc.last_disk_mtime;
		// Asked at the next check.
		if (is_changed && doc.is_modified && editor.modal.kind.is_question) continue;
		doc.last_disk_mtime = changed_at;
		if (!is_changed) continue;
		editor.workspace.invalidate_files();
		if (doc.is_modified)
		{
			editor.cancel_modal();
			editor.pending_reload_tab_index = idx;
			// No button is selected, so Enter does nothing.
			editor.modal.ask(CONFIRM_DISK_RELOAD, NONE);
			continue;
		}
		(void)reload_tab(tab);
	}
}

const String[*] IGNORED_NAMES @local = {
	"venv", "env", "node_modules", "build", "bin", "obj", "target", "dist", "out", "pkg", "dependencies", "__pycache__",
	"snap", "flatpak"
};

const String[*] BINARY_EXTENSIONS @local = {
	"png", "jpg", "jpeg", "gif", "ico", "bmp", "exe", "dll", "so", "dylib", "o", "a", "lib", "bin", "dat",
	"wasm", "zip", "tar", "gz", "7z", "pdf", "ttf", "otf", "woff", "woff2", "mp3", "wav", "mp4", "mkv",
	"class", "pdb", "zst", "data"
};

fn bool is_ignored_name(String name)
{
	if (name.starts_with(".") || name.starts_with("build_") || name.starts_with("build-")) return true;
	return array::contains(IGNORED_NAMES, name);
}

fn bool is_binary_file(String path) => array::contains(BINARY_EXTENSIONS, ((Path)path).extension() ?? "");

<* Adds the text files of `dir`, then those of its folders. *>
fn void add_files(Workspace* workspace, Path dir, int depth = 0) => @pool()
{
	PathList? entries = path::ls(tmem, dir, no_symlinks: true, rebase: dir);
	if (catch entries) return;

	List{Path} sub_dirs;
	sub_dirs.tinit();
	foreach (entry : entries)
	{
		if (workspace.files.len() == MAX_WORKSPACE_FILES) return;
		String filepath = entry;
		if (is_ignored_name(filepath.file_tbasename() ?? filepath)) continue;
		switch
		{
			case path::is_dir(entry):
				sub_dirs.push(entry);
			case path::is_file(entry) && !is_binary_file(filepath):
				workspace.files.push(filepath.copy(mem));
		}
	}
	if (depth == MAX_WORKSPACE_DEPTH) return;
	foreach (sub_dir : sub_dirs) add_files(workspace, sub_dir, depth + 1);
}
