// flameshot config file: the input is the user's flameshot.ini
// ($XDG_CONFIG_HOME/flameshot/flameshot.ini). The harness runs the real
// `flameshot config --check` through flameshot's main(), i.e.
// ConfigHandler().checkForErrors(): QSettings' INI reader, then
// checkUnrecognizedSettings, checkShortcutConflicts and checkSemantics, which
// run every key through its ValueHandler (ButtonList, UserColors,
// KeySequence, Color, FilenamePattern, SaveFileExtension, Region, bounded
// ints, ...).
//
// State kept on purpose: one private HOME/XDG tree (created once); the config
// tree is wiped and the ini rewritten before each input, with a never-reused
// mtime so Qt's QSettings cache re-reads it (fuzz::stampUniqueMtime).
#include "fuzz_common.h"
#include <QFile>

extern "C" int LLVMFuzzerInitialize(int*, char***)
{
    fuzz::init();
    return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size)
{
    fuzz::resetConfig();
    QFile ini(fuzz::configHome() + "/flameshot/flameshot.ini");
    if (!ini.open(QIODevice::WriteOnly)) {
        abort();
    }
    ini.write(reinterpret_cast<const char*>(data), static_cast<qint64>(size));
    ini.close();
    fuzz::stampUniqueMtime(ini.fileName());
    fuzz::runMain({ "config", "--check" });
    return 0;
}
