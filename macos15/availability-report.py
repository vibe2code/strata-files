#!/usr/bin/env python3
"""Lists every use of an API that macOS 15.4 lacks, across all Swift modules, in one run.

A normal build stops at the first module with errors, so a module that depends on it is never checked. This script
reads the compile commands of a build that had availability checking turned off (so every module exists), and runs
each module's type check again with the checking back on.

    scripts/swift-macos.sh build -v --build-system native \
        -Xswiftc -Xfrontend -Xswiftc -disable-availability-checking 2>&1 | tee build.log
    python3 macos15/availability-report.py build.log report.txt
"""
import re
import shlex
import subprocess
import sys
from pathlib import Path

# Options that only matter when the compiler writes files, with the number of values each takes.
DROPPED = {
    "-emit-module": 0, "-emit-dependencies": 0, "-incremental": 0, "-c": 0, "-emit-objc-header": 0, "-v": 0,
    "-enable-batch-mode": 0, "-serialize-diagnostics": 0, "-parseable-output": 0, "-emit-library": 0,
    "-emit-executable": 0, "-color-diagnostics": 0, "-use-frontend-parseable-output": 0,
    "-emit-module-path": 1, "-output-file-map": 1, "-index-store-path": 1, "-emit-objc-header-path": 1,
    "-emit-module-interface-path": 1, "-o": 1, "-emit-const-values-path": 1, "-index-unit-output-path": 1,
}
COMMAND = re.compile(r"^(?:\S*/)?swiftc\s+-module-name\s+(\S+)\s")
DIAGNOSTIC = re.compile(r"^(?P<file>/[^:]+):(?P<line>\d+):(?P<column>\d+): (?P<kind>error|warning): (?P<text>.*)$")


def commands(log):
    found = {}
    for line in log.splitlines():
        match = COMMAND.match(line)
        if match:
            # The last command for a module wins: a rebuild repeats it.
            found[match.group(1)] = shlex.split(line)
    return found


def typecheck_arguments(arguments):
    result = []
    index = 0
    while index < len(arguments):
        argument = arguments[index]
        if argument in DROPPED:
            index += 1 + DROPPED[argument]
            continue
        if argument == "-Xfrontend" and index + 1 < len(arguments) and arguments[index + 1] == "-disable-availability-checking":
            index += 2
            continue
        result.append(argument)
        index += 1
    return result + ["-typecheck", "-wmo", "-no-color-diagnostics"]


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    log = Path(sys.argv[1]).read_text(errors="replace")
    found = commands(log)
    if not found:
        sys.exit("No Swift compile commands in the build log: was the build verbose and uncached?")
    root = str(Path.cwd()) + "/"
    report = []
    total = 0
    for module, arguments in found.items():
        run = subprocess.run(typecheck_arguments(arguments), capture_output=True, text=True, errors="replace")
        output = run.stdout + run.stderr
        errors = []
        seen = set()
        for line in output.splitlines():
            match = DIAGNOSTIC.match(line)
            if not match or match.group("kind") != "error":
                continue
            entry = f"{match.group('file').replace(root, '')}:{match.group('line')}:{match.group('column')}: {match.group('text')}"
            if entry not in seen:
                seen.add(entry)
                errors.append(entry)
        status = f"{module}: {len(errors)} error(s), exit {run.returncode}"
        print(status, flush=True)
        report.append("== " + status)
        report.extend(errors)
        if run.returncode != 0 and not errors:
            # Something other than a source diagnostic stopped the check: keep the end of the output.
            report.extend("   | " + line for line in output.splitlines()[-40:])
        total += len(errors)
    report.append(f"== total: {total} error(s) in {len(found)} module(s)")
    Path(sys.argv[2]).write_text("\n".join(report) + "\n")
    print(report[-1])


if __name__ == "__main__":
    main()
