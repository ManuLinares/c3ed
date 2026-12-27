<* The part of c3ls that `c3ed --lsp` runs. c3ls declares `CliArgs` next to its `main`, which c3ed leaves out. *>
module lsp;
import std;

struct CliArgs
{
	String stdlib_path;
	String compiler_path;
	String log_path;
	LogLevel log_level;
}

fn void run_server() => server::start({ .log_level = ERROR });
