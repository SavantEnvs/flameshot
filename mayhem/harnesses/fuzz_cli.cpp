// flameshot CLI: the input is the argument list of `flameshot ...`, one
// argument per line ('\n' or NUL separates arguments). It goes through
// flameshot's real main(): CommandLineParser::parse with every option checker
// (Region / --region, colors, --path, --delay, booleans, screen number).
// Fuzzed `config -f <pattern>` values are covered by flameshot_filename.
//
// State kept on purpose: one private HOME/XDG tree (created once), wiped
// before each input, so every input starts with no config file.
//
// Command allow-list. Once the parse succeeds, `gui`/`screen`/`full`/
// `launcher` (and bare `config`) start a screen capture or a window and wait
// for the user in qApp->exec() forever, and the no-argument form starts the
// tray daemon. The harness therefore appends one fixed final argument,
// "/nonexistent/flameshot-fuzz-end": as a positional argument it is rejected
// ("not a valid argument"), as the value of --path its directory does not
// exist, and it fails every other checker (region, color, delay, bool,
// number). So the parser still runs over every fuzzed argument, and then
// stops before dispatching to a capture.
//
// The marker is appended TWICE. Before flameshot parses anything, Qt's
// QCoreApplication constructor strips its own options from argv, and
// `-qmljsdebugger` / `--qmljsdebugger` takes the NEXT argument as its value.
// An input ending in that option would swallow a single marker, the parse
// would succeed, and `screen -n 0` would open a save dialog that waits
// forever. Only the last fuzzed argument can consume a marker, and it consumes
// at most one, so the second marker always reaches flameshot's parser and is
// rejected.
#include "fuzz_common.h"

static const char kEnd[] = "/nonexistent/flameshot-fuzz-end";

extern "C" int LLVMFuzzerInitialize(int*, char***)
{
    fuzz::init();
    return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size)
{
    std::vector<std::string> args;
    std::string cur;
    for (size_t i = 0; i < size; ++i) {
        char c = static_cast<char>(data[i]);
        if (c == '\n' || c == '\0') {
            args.push_back(cur);
            cur.clear();
        } else {
            cur.push_back(c);
        }
    }
    if (!cur.empty()) {
        args.push_back(cur);
    }
    args.emplace_back(kEnd);
    args.emplace_back(kEnd);
    fuzz::resetConfig();
    fuzz::runMain(args);
    return 0;
}
