#!/usr/bin/env python3
"""Build the harnesses from upstream's own CMake/Ninja build of the `flameshot` executable.

flameshot has no library target: every source is compiled straight into the executable. So the
harnesses reuse the app's exact compile command (from compile_commands.json, for src/main.cpp) and its
exact final link line (`ninja -t commands src/flameshot`), with src/main.cpp recompiled as
`flameshot_main` and the harness objects added. Nothing upstream is edited.

  flameshot_link.py compile <build-dir> <out.o>              main.cpp with -Dmain=flameshot_main
  flameshot_link.py harness <build-dir> <harness.cpp> <out.o> a harness, with main.cpp's flags
  flameshot_link.py link <build-dir> <out> <obj|flag>...      the app's link line, main.cpp.o swapped
"""

import json
import os
import shlex
import subprocess
import sys

DEP_FLAGS_WITH_ARG = {"-MT", "-MF", "-MQ"}


def main_cpp_entry(build):
    with open(os.path.join(build, "compile_commands.json")) as f:
        entries = json.load(f)
    for e in entries:
        if os.path.normpath(e["file"]).endswith("/src/main.cpp"):
            return e
    sys.exit("flameshot_link: src/main.cpp not in compile_commands.json")


def compile_args(entry, source, out, extra):
    args = entry["arguments"] if "arguments" in entry else shlex.split(entry["command"])
    res = []
    skip = False
    for i, a in enumerate(args):
        if skip:
            skip = False
            continue
        if a in DEP_FLAGS_WITH_ARG or a == "-o":
            skip = True
            continue
        if a in ("-MD", "-MMD", "-c"):
            continue
        if os.path.normpath(os.path.join(entry["directory"], a)) == os.path.normpath(
            os.path.join(entry["directory"], entry["file"])
        ):
            continue
        res.append(a)
    return res + extra + ["-c", source, "-o", out]


def run(args, cwd):
    print("+", " ".join(shlex.quote(a) for a in args), flush=True)
    subprocess.run(args, cwd=cwd, check=True)


def link_line(build):
    out = subprocess.run(
        ["ninja", "-C", build, "-t", "commands", "src/flameshot"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip().splitlines()
    line = out[-1]
    # Ninja wraps links as `: && <cmd> && :`.
    parts = [p.strip() for p in line.split("&&")]
    cmds = [p for p in parts if p and p != ":"]
    return [c for c in cmds if " -o src/flameshot" in c][0]


def main():
    op, build = sys.argv[1], os.path.abspath(sys.argv[2])
    entry = main_cpp_entry(build)
    if op == "compile":
        out = os.path.abspath(sys.argv[3])
        run(compile_args(entry, entry["file"], out, ["-Dmain=flameshot_main"]), entry["directory"])
    elif op == "harness":
        src, out = os.path.abspath(sys.argv[3]), os.path.abspath(sys.argv[4])
        inc = "-I" + os.path.dirname(src)
        run(compile_args(entry, src, out, [inc]), entry["directory"])
    elif op == "link":
        out, extra = os.path.abspath(sys.argv[3]), sys.argv[4:]
        args = shlex.split(link_line(build))
        res = []
        skip = False
        swapped = False
        for a in args:
            if skip:
                skip = False
                continue
            if a == "-o":
                skip = True
                continue
            if a.endswith("/main.cpp.o"):
                res.extend(extra)
                swapped = True
                continue
            res.append(a)
        if not swapped:
            sys.exit("flameshot_link: main.cpp.o not on the link line")
        run(res + ["-o", out], build)
    else:
        sys.exit("flameshot_link: unknown op " + op)


if __name__ == "__main__":
    main()
