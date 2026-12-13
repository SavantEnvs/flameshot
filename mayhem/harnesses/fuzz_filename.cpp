// flameshot filename pattern: the input is the PATTERN of
// `flameshot config --filename PATTERN`, run through flameshot's real main():
// ConfigHandler::setFilenamePattern (its FilenamePattern value check), then
// FileNameHandler::parsedPattern -> parseFilename -> strfparse (strftime
// specifier handling) and the printed example. An argv string cannot hold a
// NUL byte, so the pattern is the input up to its first NUL.
//
// State kept on purpose: one private HOME/XDG tree (created once), wiped
// before each input; the command writes the pattern into that config.
#include "fuzz_common.h"
#include <cstring>

extern "C" int LLVMFuzzerInitialize(int*, char***)
{
    fuzz::init();
    return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size)
{
    const char* p = reinterpret_cast<const char*>(data);
    std::string pattern(p, strnlen(p, size));
    fuzz::resetConfig();
    fuzz::runMain({ "config", "--filename", pattern });
    return 0;
}
