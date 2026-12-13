#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# flameshot ships no unit tests (tests/ holds two manual scripts that need a running daemon), so the
# oracle is a known-answer suite over the CLI of the normally-built app (build-tests/src/flameshot,
# built by build.sh): each case runs one command in a fresh private HOME/XDG tree and asserts its
# exact output, exit status, or the config file it writes.
F="$SRC/build-tests/src/flameshot"
[ -x "$F" ] || { echo "test.sh: $F missing - build.sh must build it" >&2; emit_ctrf flameshot-cli 0 1; exit 1; }
export QT_QPA_PLATFORM=offscreen LC_ALL=C.UTF-8
unset DBUS_SESSION_BUS_ADDRESS
WORK=$(mktemp -d "${TMPDIR:-/tmp}/flameshot-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
passed=0 failed=0
n=0
fresh() { n=$((n+1)); export HOME="$WORK/h$n" XDG_CONFIG_HOME="$WORK/h$n/config"; mkdir -p "$XDG_CONFIG_HOME/flameshot"; INI="$XDG_CONFIG_HOME/flameshot/flameshot.ini"; }
ok()   { passed=$((passed+1)); echo "PASS: $1"; }
bad()  { failed=$((failed+1)); echo "FAIL: $1"; printf '%s\n' "$2" | sed 's/^/    /'; }
# check <name> <expected exit> <grep -F needle> <cmd...>
check() {
  local name="$1" want_rc="$2" needle="$3"; shift 3
  local out rc
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" -eq "$want_rc" ] && printf '%s\n' "$out" | grep -qF -- "$needle"; then ok "$name"; else bad "$name (rc=$rc)" "$out"; fi
}

fresh; check "version"                0 "Flameshot v"                      "$F" --version
fresh; check "help lists subcommands" 0 "Start a manual capture in GUI mode." "$F" --help
fresh; check "unknown argument"       0 "'bogus' is not a valid argument." "$F" bogus
fresh; check "region rejects garbage" 0 "Invalid region, use 'WxH+X+Y'"    "$F" gui --region abc
fresh; check "delay must be numeric"  0 "Invalid delay"                    "$F" gui --delay x1
fresh; check "color checker"          0 "Invalid color"                    "$F" config --maincolor notacolor
fresh; check "bool checker"           0 "Invalid value, it must be defined as 'true' or 'false'" "$F" config --trayicon maybe
fresh; check "option needs value"     0 "Expected value after the option 'region'." "$F" gui --region
year=$(date +%Y)
fresh; check "filename pattern parsed" 0 "Parsed pattern example: ${year}-fixed_x" "$F" config --filename "%Y-fixed_x"
fresh; "$F" config --maincolor red --filename "a%%b" >/dev/null 2>&1
if grep -qx 'uiColor=#ff0000' "$INI" 2>/dev/null && grep -qx 'filenamePattern=a%%b' "$INI"; then ok "config writes ini"; else bad "config writes ini" "$(cat "$INI" 2>&1)"; fi
fresh; printf '[General]\nuiColor=#00ff00\nshowHelp=false\n' > "$INI"
check "config --check clean ini"      0 "No errors detected."              "$F" config --check
fresh; printf '[General]\nnotAKey=1\n' > "$INI"
check "config --check unknown key"    1 "Unrecognized setting: 'notAKey'"  "$F" config --check
fresh; printf '[Shortcuts]\nNOT_A_SHORTCUT=Ctrl+Q\n' > "$INI"
check "config --check bad shortcut"   1 "Unrecognized shortcut name: 'NOT_A_SHORTCUT'" "$F" config --check

emit_ctrf flameshot-cli "$passed" "$failed" 0
