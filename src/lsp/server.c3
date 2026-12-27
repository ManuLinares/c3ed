<* The part of c3ls that `c3ed --lsp` runs. *>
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
