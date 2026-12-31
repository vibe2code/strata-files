#!/usr/bin/env python3
"""Checks that macOS has everything an app's executables need from it to start.

    python3 macos15/check-imports.py "path/to/Strata Files.app"              against the system this Mac runs
    python3 macos15/check-imports.py "path/to/Strata Files.app" --sdk SDK    against an SDK's list of that system

dyld refuses to start a program when a library it requires is missing, or when a library lacks a symbol the program
requires: one call to something newer than the system, left without `#available`, and the app never opens. This reads
each executable's required libraries and symbols and looks every one up, without starting anything, so it also covers
the helpers a launch doesn't start. A symbol the app can do without (a weak import) is not checked.

Without --sdk, run it on the oldest macOS the app supports, on a Mac with the chip the app is built for: the names a
system offers differ a little between chips. With --sdk any Mac will do: the SDK of the oldest macOS the app supports
lists what each of that system's libraries offers on Apple silicon.
"""
import argparse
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


class RunningSystem:
    """The macOS this script runs on, asked through the dynamic linker."""

    def __init__(self):
        self.architecture = platform.machine()
        self.name = f"macOS {run('sw_vers', '-productVersion').strip()}"
        self.process = ctypes.CDLL(None)

    def load(self, library):
        try:
            ctypes.CDLL(library)
        except OSError:
            return False
        return True

    def has(self, symbol):
        try:
            getattr(self.process, symbol.removeprefix("_"))
        except AttributeError:
            return False
        return True


class SDK:
    """The macOS an SDK describes. Its .tbd files name what each system library offers."""

    REEXPORTS = re.compile(r"^reexported-libraries:\n((?:[ \t]+.*\n)+)", re.MULTILINE)

    def __init__(self, path):
        self.architecture = "arm64"
        self.path = path
        self.name = path.name.removesuffix(".sdk")
        self.symbols = set()
        self.loaded = set()

    def load(self, library):
        if library in self.loaded:
            return True
        stub = (self.path / library.lstrip("/")).with_suffix(".tbd")
        if not stub.is_file():
            return False
        self.loaded.add(library)
        # The system's own libraries are arm64e. nm prints "address type name".
        for line in run("xcrun", "nm", "--arch=arm64e", str(stub)).splitlines():
            fields = line.split(maxsplit=2)
            if len(fields) == 3:
                self.symbols.add(fields[2])
        # A library also offers what it passes on from others. One that has no file of its own is part of this file.
        for section in self.REEXPORTS.findall(stub.read_text(encoding="utf-8")):
            for other in re.findall(r"'(/[^']+)'|(?<=[\s\[])(/[^\s,\]]+)", section):
                self.load(other[0] or other[1])
        return True

    def has(self, symbol):
        return symbol in self.symbols


def run(*command):
    return subprocess.run(command, capture_output=True, text=True, check=True).stdout


def is_built_for(architecture, executable):
    return architecture in run("lipo", "-archs", str(executable)).split()


def libraries(executable, architecture):
    """(path, required) for each library the executable names, the system's own only."""
    for line in run("otool", "-arch", architecture, "-L", str(executable)).splitlines():
        match = LIBRARY.match(line)
        if match and match.group(1).startswith(("/System/", "/usr/lib/")):
            yield match.group(1), match.group(2) is None


def imports(executable, architecture):
    """(symbol, library name) for each symbol the executable requires."""
    for line in run("dyld_info", "-arch", architecture, "-imports", str(executable)).splitlines():
        match = IMPORT.match(line)
        if match and not match.group(2):
            yield match.group(1), match.group(3)


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--sdk", type=Path)
    options = parser.parse_args()
    app = options.app
    system = SDK(options.sdk) if options.sdk else RunningSystem()
    problems = []
    checked = 0
    for executable in executables(app):
        if not is_built_for(system.architecture, executable):
            continue
        name = executable.relative_to(app)
        system_names = set()
        for path, required in libraries(executable, system.architecture):
            system_names.add(Path(path).name.split(".")[0])
            if not system.load(path) and required:
                problems.append(f"{name}: requires {path}, which {system.name} lacks")
        for symbol, library in imports(executable, system.architecture):
            if library not in system_names:
                continue  # The app's own frameworks travel with it.
            checked += 1
            if not system.has(symbol):
                problems.append(f"{name}: requires {symbol} from {library}, which {system.name} lacks")
    if checked == 0:
        sys.exit(f"Nothing in {app.name} is built for {system.architecture}: nothing was checked.")
    if problems:
        print("\n".join(problems))
        sys.exit(f"{system.name} can't start this app: {len(problems)} missing.")
    print(f"{system.name} has all {checked} symbols the app's executables require.")


if __name__ == "__main__":
    main()
