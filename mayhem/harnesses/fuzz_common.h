// Shared setup for the flameshot harnesses: both drive flameshot's real main()
// (src/main.cpp, compiled with -Dmain=flameshot_main), i.e. the CLI entry point.
//
// Per input, runMain() resets ConfigHandler's error statics, runs main(), and
// deletes any QCoreApplication main() left alive. Kept across inputs on
// purpose: the ConfigHandler::getInstance() singleton and its
// QFileSystemWatcher (created once by upstream, behind a function-local
// static). Neither holds input-derived state that is read back: the watcher's
// fileChanged slot only runs from an event loop, and no path these harnesses
// reach runs one; the singleton's QSettings is never written, and its cached
// file is forced to re-read (see stampUniqueMtime).
#pragma once
#include "utils/confighandler.h"
#include <QByteArray>
#include <QCoreApplication>
#include <QDir>
#include <QString>
#include <cstdint>
#include <cstdlib>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <vector>

extern int flameshot_main(int argc, char* argv[]);

namespace fuzz {

// ConfigHandler keeps its error state in private statics
// (src/utils/confighandler.h: m_hasError, m_errorCheckPending,
// m_skipNextErrorCheck). Once m_hasError is set, setValue() is a no-op and
// value() returns fallbacks, so one input's bad config would change how every
// later input runs. The standard explicit-instantiation access idiom (legal
// C++, [temp.explicit]) names them without editing upstream, so runMain() can
// put them back to their initial values (confighandler.cpp:847-849) before
// each input.
template<typename Tag, typename Tag::type M>
struct Access
{
    friend typename Tag::type get(Tag) { return M; }
};
struct HasErrorTag
{
    using type = bool*;
    friend type get(HasErrorTag);
};
struct ErrorCheckPendingTag
{
    using type = bool*;
    friend type get(ErrorCheckPendingTag);
};
struct SkipNextErrorCheckTag
{
    using type = bool*;
    friend type get(SkipNextErrorCheckTag);
};
template struct Access<HasErrorTag, &ConfigHandler::m_hasError>;
template struct Access<ErrorCheckPendingTag, &ConfigHandler::m_errorCheckPending>;
template struct Access<SkipNextErrorCheckTag,
                       &ConfigHandler::m_skipNextErrorCheck>;

inline void resetConfigHandlerState()
{
    *get(HasErrorTag()) = false;
    *get(ErrorCheckPendingTag()) = true;
    *get(SkipNextErrorCheckTag()) = false;
}

// A private HOME/XDG tree so the run never touches the real user's config.
// $XDG_CONFIG_HOME/flameshot/flameshot.ini is where ConfigHandler (QSettings,
// IniFormat, UserScope, org+app "flameshot") reads and writes.
inline QString& configHome()
{
    static QString dir;
    return dir;
}

inline void init()
{
    const char* tmp = getenv("TMPDIR");
    std::string tmpl = std::string(tmp && *tmp ? tmp : "/tmp") +
                       "/flameshot-fuzz-XXXXXX";
    std::vector<char> buf(tmpl.begin(), tmpl.end());
    buf.push_back('\0');
    if (!mkdtemp(buf.data())) {
        abort();
    }
    QString root = QString::fromLocal8Bit(buf.data());
    configHome() = root + "/config";
    setenv("HOME", buf.data(), 1);
    setenv("XDG_CONFIG_HOME", configHome().toLocal8Bit().constData(), 1);
    setenv("XDG_CACHE_HOME", (root + "/cache").toLocal8Bit().constData(), 1);
    setenv("XDG_DATA_HOME", (root + "/data").toLocal8Bit().constData(), 1);
    // No display and no session bus: the CLI parse path needs neither.
    setenv("QT_QPA_PLATFORM", "offscreen", 1);
    unsetenv("DBUS_SESSION_BUS_ADDRESS");
    setenv("LANG", "C", 1);
}

// Per-input reset: `flameshot config -f/-m/-k/-t/-a/-n ...` writes the config
// file (and the autostart entry), so wipe the whole private config tree before
// every input; each input then starts from "no config file", like a fresh user.
inline void resetConfig()
{
    QDir(configHome()).removeRecursively();
    QDir().mkpath(configHome() + "/flameshot");
}

// Qt's QSettings keeps parsed config files in a process-wide cache and only
// re-reads a file when its size or mtime changed (QConfFileSettingsPrivate::
// syncConfFile). The ConfigHandler::getInstance() singleton holds the file's
// cache entry forever, so an input file rewritten with the same size in the
// same mtime tick would be checked against the previous input's contents.
// Stamping every freshly written input with an mtime that was never used
// before (a counter, far from wall-clock time) forces each input to be parsed
// from disk.
inline void stampUniqueMtime(const QString& path)
{
    static long counter = 0;
    struct timespec ts[2];
    ts[0].tv_sec = ts[1].tv_sec = 1000000000L + (++counter);
    ts[0].tv_nsec = ts[1].tv_nsec = 0;
    if (utimensat(AT_FDCWD, path.toLocal8Bit().constData(), ts, 0) != 0) {
        abort();
    }
}

// Runs flameshot's main() with argv[0]="flameshot" followed by `args`.
// main() creates a QCoreApplication but deletes it only on its success paths
// (`finish:` / the capture branches); its error returns (parse failure,
// `config --check` errors) leave it alive. Delete whatever app is still alive
// once main() returns, so every input starts with no application object, as a
// fresh process does, and reset ConfigHandler's error state before each run.
inline int runMain(const std::vector<std::string>& args)
{
    std::vector<std::string> owned;
    owned.reserve(args.size() + 1);
    owned.emplace_back("flameshot");
    owned.insert(owned.end(), args.begin(), args.end());
    std::vector<char*> argv;
    for (auto& s : owned) {
        argv.push_back(s.data());
    }
    argv.push_back(nullptr);
    int argc = static_cast<int>(owned.size());
    resetConfigHandlerState();
    int ret = flameshot_main(argc, argv.data());
    delete QCoreApplication::instance();
    return ret;
}

} // namespace fuzz
