// flameshot app launcher: the input is one XDG .desktop file. The "Open With"
// launcher (src/tools/launcher/applauncherwidget.cpp) scans the application
// directories with DesktopFileParser::processDirectory and groups the entries
// with getAppsByCategory; the harness does the same over a private directory
// that holds only the input, as app.desktop: parseDesktopFile's line parser
// (Name/GenericName/Comment with locale variants, Icon via QIcon::fromTheme,
// Exec, Categories, Terminal, NoDisplay/Hidden, Type).
//
// State kept on purpose: one QGuiApplication (offscreen platform, needed for
// QIcon) and one private directory, created once; the .desktop file is
// rewritten and a fresh DesktopFileParser built for every input. Qt's icon
// theme cache is only filled from the system theme, never from the input.
#include "fuzz_common.h"
#include "utils/desktopfileparse.h"
#include <QFile>
#include <QGuiApplication>

static QString g_dir;

extern "C" int LLVMFuzzerInitialize(int* argc, char*** argv)
{
    fuzz::init();
    static int qargc = 1;
    static char name[] = "flameshot";
    static char* qargv[] = { name, nullptr };
    new QGuiApplication(qargc, qargv);
    g_dir = fuzz::configHome() + "/../applications";
    QDir().mkpath(g_dir);
    return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size)
{
    QFile f(g_dir + "/app.desktop");
    if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        abort();
    }
    f.write(reinterpret_cast<const char*>(data), static_cast<qint64>(size));
    f.close();

    DesktopFileParser parser;
    parser.processDirectory(QDir(g_dir));
    // The launcher's category list (applauncherwidget.cpp).
    QStringList categories({ "AudioVideo", "Audio", "Video", "Development",
                             "Graphics", "Network", "Office", "Science",
                             "Settings", "System", "Utility" });
    auto apps = parser.getAppsByCategory(categories);
    for (auto it = apps.cbegin(); it != apps.cend(); ++it) {
        for (const DesktopAppData& app : it.value()) {
            (void)app.name.size();
            (void)app.exec.size();
        }
    }
    return 0;
}
