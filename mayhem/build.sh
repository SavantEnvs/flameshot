#!/usr/bin/env bash
#
# mayhem/build.sh — build this repo's fuzz harness(es). EDIT per repo.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) already exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#                       (ASan + UBSan, both set to HALT — so Mayhem catches memory AND UB defects)
#   DEBUG_FLAGS         -g -gdwarf-3   (DWARF debug info — always on for fuzz/standalone builds,
#                       independent of the sanitizer off-switch; DWARF version must be < 4)
#   RUST_DEBUG_FLAGS    -C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3
#                       (thread through RUSTFLAGS on every cargo-fuzz build)
#   GO_DEBUG_FLAGS      -gcflags=all=-N -l
#                       (thread through go build / go-fuzz-build so the linked ELF keeps symbols)
#   SRC                 /mayhem (the repo source)
#
# Contract: build EVERYTHING here — one runnable binary per fuzz harness, AND the project's test
# suite (so mayhem/test.sh only has to RUN it, never compile). Keep it ADDITIVE (build upstream as
# upstream documents; don't edit upstream files). IMPORTANT: build the PROJECT ITSELF with
# $SANITIZER_FLAGS and $DEBUG_FLAGS (not just the harness) so the fuzzed code is instrumented
# AND carries DWARF < 4 symbols — otherwise ASan/UBSan only see the harness, not the library
# you're trying to find bugs in, and backtraces won't resolve project source lines. Build the TEST
# suite with the project's NORMAL flags (a clean, independent build) so test.sh stays an honest
# functional oracle and won't false-fail on benign UB. Leave the test binary/runner where test.sh
# expects it.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# Build knobs come from the ENVIRONMENT (overridable), with sane defaults — no if-statements,
# just parameter-expansion fallbacks. Default sanitizers are the base's ASan+UBSan (halting); override
# per build via the Dockerfile's `--build-arg SANITIZER_FLAGS="..."`.
# NB: SANITIZER_FLAGS uses `=` (no colon) on purpose — `=` only fills when the var is UNSET, so an
# explicit EMPTY value (`--build-arg SANITIZER_FLAGS=`) is honored and builds with NO sanitizers
# (useful when you want the program's natural crash / full backtrace, not an ASan report). The other
# knobs use `:=` (default on empty too). MAYHEM_JOBS sets build parallelism (falls back to nproc).
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
# DEBUG_FLAGS carries DWARF debug info INDEPENDENTLY of the sanitizer off-switch (so an empty
# SANITIZER_FLAGS still yields DWARF symbols). DWARF MUST be < 4 (Mayhem triage can't read >=4); clang-19's
# plain `-g` emits DWARF-5, so `-gdwarf-3` is explicit. Apply $DEBUG_FLAGS to the fuzz/harness/standalone
# builds (NOT the test/oracle build). Rust/Go carry the same intent via their language flags below.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${RUST_DEBUG_FLAGS:=-C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3}"
: "${GO_DEBUG_FLAGS:=-gcflags=all=-N -l}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
# COVERAGE_FLAGS: empty by default → no effect on the normal oracle build. Set it via the Dockerfile's
# `--build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping"` to instrument the TEST
# build for source-coverage measurement (how much of the project the test suite actually exercises —
# a quality signal for the oracle; complements the anti-reward-hack sabotage check). APPEND it to the
# test build's compile+link flags in step 3 (NOT the fuzz build); after `test.sh` runs, merge with
# `llvm-profdata` and report with `llvm-cov`. Empty value is honored (`=`, not `:=`).
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS RUST_DEBUG_FLAGS GO_DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

# Upstream's own CMake build (one `flameshot` executable). Qt-Color-Widgets comes from the in-image
# copy (Dockerfile, $QCW_SRC) with FetchContent's downloads off; KDSingleApplication (only used by the
# tray daemon) and the network update checker are switched off; warnings are not errors under clang-19.
: "${QCW_SRC:=/opt/toolchains/deps/qt-color-widgets-5d52e907e50dc88cf969b41cea44665ff6c475b1/src}"
CMAKE_COMMON=(
  -GNinja
  -DUSE_KDSINGLEAPPLICATION=OFF
  -DDISABLE_UPDATE_CHECKER=ON
  -DWARNINGS_AS_ERRORS=OFF
  -DFETCHCONTENT_SOURCE_DIR_QTCOLORWIDGETS="$QCW_SRC"
  -DFETCHCONTENT_FULLY_DISCONNECTED=ON
)

# 1) The test/oracle build: the project's NORMAL flags (build-tests/ is gitignored by upstream's
#    `*build-*` pattern). mayhem/test.sh runs build-tests/src/flameshot.
cmake -S . -B build-tests "${CMAKE_COMMON[@]}" \
  -DCMAKE_C_FLAGS="$COVERAGE_FLAGS" -DCMAKE_CXX_FLAGS="$COVERAGE_FLAGS" \
  -DCMAKE_EXE_LINKER_FLAGS="$COVERAGE_FLAGS"
cmake --build build-tests -j"$MAYHEM_JOBS" --target flameshot

# 2) The fuzz build: the whole app instrumented (ASan+UBSan, SanCov via fuzzer-no-link, DWARF 3).
#    Build type "Fuzz" has no per-config flags, so upstream's default RelWithDebInfo `-O2 -g -DNDEBUG`
#    (which re-adds plain -g and defines NDEBUG) is not appended; -O1 is ours.
#    Qt6::Core still adds -DQT_NO_DEBUG for every non-Debug config, which compiles out Q_ASSERT and
#    the inline Q_ASSERT_X bounds checks in Qt's container headers (QList::at, operator[],
#    removeLast, first/last) that flameshot's parser calls. -UQT_NO_DEBUG puts them back: CMake/Ninja
#    places CMAKE_CXX_FLAGS after the -D defines, and flameshot_link.py reuses main.cpp's compile
#    command for fuzz-main.o and the harnesses, so the -U wins there too. A failed assert calls
#    qt_assert -> qFatal -> abort, which the fuzzer reports as a crash.
#    UBSan `vptr` is relaxed (only that check): flameshot uses the `qApp` macro, a static downcast to
#    QApplication, while the CLI runs under a plain QCoreApplication (e.g. src/utils/pathinfo.cpp:23,
#    reached by every CLI invocation), so with vptr on, every input aborts on the same benign report.
#    The rest of UBSan and ASan stay on and halting; ${SANITIZER_FLAGS:+...} keeps an empty
#    SANITIZER_FLAGS a no-sanitizer build.
FUZZ_FLAGS="$SANITIZER_FLAGS ${SANITIZER_FLAGS:+-fno-sanitize=vptr} $DEBUG_FLAGS -O1 -UQT_NO_DEBUG -fsanitize=fuzzer-no-link"
cmake -S . -B build-fuzz "${CMAKE_COMMON[@]}" -DCMAKE_EXPORT_COMPILE_COMMANDS=ON -DCMAKE_BUILD_TYPE=Fuzz \
  -DCMAKE_C_FLAGS="$FUZZ_FLAGS" -DCMAKE_CXX_FLAGS="$FUZZ_FLAGS"
cmake --build build-fuzz -j"$MAYHEM_JOBS" --target flameshot

# 3) The harnesses drive flameshot's real main(): recompile src/main.cpp with its exact compile
#    command plus -Dmain=flameshot_main, then reuse the app's own final link line with that object
#    in place of main.cpp.o and the harness (+ libFuzzer or the standalone driver) added.
B="$SRC/build-fuzz"
python3 "$SRC/mayhem/harnesses/flameshot_link.py" compile "$B" "$B/fuzz-main.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$B/standalone_main.o"
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.cc" -o "$B/lsan_off.o"
for h in cli config filename desktop; do
  python3 "$SRC/mayhem/harnesses/flameshot_link.py" harness "$B" \
    "$SRC/mayhem/harnesses/fuzz_$h.cpp" "$B/fuzz_$h.o"
  python3 "$SRC/mayhem/harnesses/flameshot_link.py" link "$B" "$SRC/flameshot_$h" \
    "$B/fuzz-main.o" "$B/fuzz_$h.o" "$B/lsan_off.o" $LIB_FUZZING_ENGINE
  python3 "$SRC/mayhem/harnesses/flameshot_link.py" link "$B" "$SRC/flameshot_$h-standalone" \
    "$B/fuzz-main.o" "$B/fuzz_$h.o" "$B/lsan_off.o" "$B/standalone_main.o"
done
ls -l "$SRC"/flameshot_{cli,config,filename,desktop}{,-standalone}
