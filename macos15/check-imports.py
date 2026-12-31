#!/usr/bin/env python3
"""Checks that this Mac's system has everything an app's executables need from it to start.

    python3 macos15/check-imports.py "path/to/Strata Files.app"

dyld refuses to start a program when a library it requires is missing, or when a library lacks a symbol the program
requires: one call to something newer than the system, left without `#available`, and the app never opens. This reads
each executable's required libraries and symbols and looks every one up in the running system, without starting
anything, so it also covers the helpers a launch doesn't start.

Run it on the oldest macOS the app supports, on a Mac with the chip the app is built for: the names a system offers
differ a little between chips. A symbol the app can do without (a weak import) is not checked.
"""
import ctypes
import platform
import re
import subprocess
import sys
from pathlib import Path

IMPORT = re.compile(r"^\s+0x[0-9A-Fa-f]+\s+(\S+)\s+(\[weak-import\]\s+)?\(from ([^)]+)\)\s*$")
LIBRARY = re.compile(r"^\s+(\S+) \(compatibility version [^)]*?(, weak)?\)$")


def executables(app):
    for path in sorted(app.rglob("*")):
        if path.is_file() and not path.is_symlink():
            with path.open("rb") as file:
                # Mach-O, 64-bit, either byte order, or a universal file.
                if file.read(4) in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe"):
                    yield path


ARCHITECTURE = platform.machine()


def run(*command):
    return subprocess.run(command, capture_output=True, text=True, check=True).stdout


def has_this_architecture(executable):
    return ARCHITECTURE in run("lipo", "-archs", str(executable)).split()


def libraries(executable):
    """(path, required) for each library the executable names, the system's own only."""
    for line in run("otool", "-arch", ARCHITECTURE, "-L", str(executable)).splitlines():
        match = LIBRARY.match(line)
        if match and match.group(1).startswith(("/System/", "/usr/lib/")):
            yield match.group(1), match.group(2) is None


def imports(executable):
    """(symbol, library name) for each symbol the executable requires."""
    for line in run("dyld_info", "-arch", ARCHITECTURE, "-imports", str(executable)).splitlines():
        match = IMPORT.match(line)
        if match and not match.group(2):
            yield match.group(1), match.group(3)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    app = Path(sys.argv[1])
    process = ctypes.CDLL(None)
    problems = []
    checked = 0
    for executable in executables(app):
        if not has_this_architecture(executable):
            continue
        name = executable.relative_to(app)
        system_names = set()
        for path, required in libraries(executable):
            system_names.add(Path(path).name.split(".")[0])
            try:
                ctypes.CDLL(path)
            except OSError:
                if required:
                    problems.append(f"{name}: requires {path}, which this system lacks")
        for symbol, library in imports(executable):
            if library not in system_names:
                continue  # The app's own frameworks travel with it.
            checked += 1
            try:
                getattr(process, symbol.removeprefix("_"))
            except AttributeError:
                problems.append(f"{name}: requires {symbol} from {library}, which this system lacks")
    system = run("sw_vers", "-productVersion").strip()
    if checked == 0:
        sys.exit(f"Nothing in {app.name} is built for this Mac's chip ({ARCHITECTURE}): nothing was checked.")
    if problems:
        print("\n".join(problems))
        sys.exit(f"macOS {system} can't start this app: {len(problems)} missing.")
    print(f"macOS {system} has all {checked} symbols the app's executables require.")


if __name__ == "__main__":
    main()
