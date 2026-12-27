module c3ed;
import std, lsp;

<* `path` with a `~` at its start as the home folder. *>
fn String resolve_path_string(String path)
{
	if (path == "~" || path.starts_with("~/") || path.starts_with("~\\"))
	{
		if (try home = path::home_directory(tmem)) return string::tformat("%s%s", home, path[1..]);
	}
	return path;
}

struct Diagnostic
{
	String uri;
	LspRange range;
	String message;
	DiagnosticSeverity severity;
}

fn void Diagnostic.free(&self)
{
	self.uri.free(mem);
	self.message.free(mem);
}

fn bool Diagnostic.is_at(&self, Document* doc, BytePos pos)
{
	if (self.uri != doc.uri) return false;
	return pos >= doc.get_pos_from_lsp(self.range.start) && pos <= doc.get_pos_from_lsp(self.range.end);
}

struct DiagnosticStore
{
	List{Diagnostic} items;
}

fn void DiagnosticStore.clear(&self)
{
	foreach (&item : self.items) item.free();
	self.items.clear();
}

<* Replaces the diagnostics of one file. *>
fn void DiagnosticStore.set(&self, String uri, LspDiagnostic[] diagnostics)
{
	foreach_r (i, &old : self.items)
	{
		if (old.uri != uri) continue;
		old.free();
		self.items.remove_at(i);
	}
	foreach (&diagnostic : diagnostics)
	{
		self.items.push({
			.uri = uri.copy(mem),
			.range = diagnostic.range,
			.message = diagnostic.message.copy(mem),
			.severity = diagnostic.severity
		});
	}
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

fn void GitDiffStore.update(&self, String filepath) => @pool()
{
	$if !env::WIN32:
		self.hunks.clear();
		if (!config::settings.show_git_gutter || !file::exists(filepath) || is_binary_file(filepath)) return;

		Process? git = spawn_reader({ "git", "--no-pager", "diff", "--no-color", "-U0", "--", filepath });
		if (catch git) return;
		git.@each_line(; line)
		{
			if (line.starts_with("@@ -")) self.add_hunk(line);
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
	DiagnosticStore diagnostics;
	<* Seconds since the open files were last compared with the disk. *>
	float watch_timer;
}

fn void Workspace.init(&self, String root_dir)
{
	*self = { .root_dir = root_dir.copy(mem) };
	self.files.init(mem, 512);
	self.diagnostics.items.init(mem, 32);
}

fn void Workspace.free(&self)
{
	self.root_dir.free(mem);
	self.invalidate_files();
	self.files.free();
	self.diagnostics.clear();
	self.diagnostics.items.free();
}

fn void Workspace.invalidate_files(&self)
{
	foreach (filepath : self.files) filepath.free(mem);
	self.files.clear();
	self.files_valid = false;
}

fn void Workspace.refresh_files(&self) => @pool()
{
	self.invalidate_files();
	self.add_files((Path)self.root_dir);
	self.files_valid = true;
}

fn void Workspace.ensure_files(&self)
{
	if (!self.files_valid) self.refresh_files();
}

<* Reloads the files that changed on disk, after asking if there are unsaved changes. *>
fn void Editor.poll_disk_changes(&self, float dt)
{
	self.workspace.watch_timer += dt;
	if (self.workspace.watch_timer < config::TIMING.file_watcher_interval) return;
	self.workspace.watch_timer = 0;

	foreach (int i, &tab : self.tabs)
	{
		Document* doc = &tab.doc;
		if (!doc.is_file_specified) continue;
		Time? changed_at = file::last_modified(doc.filepath);
		if (catch changed_at) continue;
		bool is_changed = doc.last_disk_mtime && changed_at > doc.last_disk_mtime;
		// One question at a time. This one waits for the next check.
		if (is_changed && doc.is_modified && self.modal.kind.is_question) continue;
		doc.last_disk_mtime = changed_at;
		if (!is_changed) continue;
		self.workspace.invalidate_files();
		if (doc.is_modified)
		{
			self.cancel_modal();
			self.pending_reload_tab_index = i;
			// It opens while typing, so Enter must not answer it yet.
			self.modal.ask(CONFIRM_DISK_RELOAD, NONE);
			continue;
		}
		(void)tab.reload();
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
fn void Workspace.add_files(&self, Path dir, int depth = 0) => @pool()
{
	PathList? entries = path::ls(tmem, dir, no_symlinks: true, rebase: dir);
	if (catch entries) return;

	List{Path} sub_dirs;
	sub_dirs.tinit();
	foreach (entry : entries)
	{
		if (self.files.len() == MAX_WORKSPACE_FILES) return;
		String filepath = entry;
		if (is_ignored_name(filepath.file_tbasename() ?? filepath)) continue;
		switch
		{
			case path::is_dir(entry):
				sub_dirs.push(entry);
			case path::is_file(entry) && !is_binary_file(filepath):
				self.files.push(filepath.copy(mem));
		}
	}
	if (depth == MAX_WORKSPACE_DEPTH) return;
	foreach (sub_dir : sub_dirs) self.add_files(sub_dir, depth + 1);
}
