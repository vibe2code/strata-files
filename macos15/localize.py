#!/usr/bin/env python3
"""Translations of the text this fork adds (`forkText("…")` in the code), kept apart from upstream's.

    python3 macos15/localize.py RESOURCES    writes RESOURCES/<code>.lproj/Fork.strings for every Localization/<code>.json
    python3 macos15/localize.py --check      fails when the code and the translations don't name the same texts

A language without a file here shows these texts in English.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TEXT = re.compile(r'forkText\(\s*"((?:[^"\\]|\\\((?:[^()]|\([^()]*\))*\)|\\.)*)"')
VALUE = re.compile(r"\\\(((?:[^()]|\([^()]*\))*)\)")
# Read by macOS from another file.
INFO = "infoplist."


def keys():
    found = {}
    for path in sorted((ROOT / "Sources").rglob("*.swift")):
        for match in TEXT.finditer(path.read_text(encoding="utf-8")):
            # A number is written %lld in a strings file, anything else %@.
            key = VALUE.sub(lambda value: "%lld" if value.group(1).endswith(".count") else "%@", match.group(1))
            found[key.replace('\\"', '"')] = path.relative_to(ROOT)
    return found


def quoted(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    languages = {path.stem: json.loads(path.read_text(encoding="utf-8")) for path in sorted((ROOT / "macos15/Localization").glob("*.json"))}
    if sys.argv[1] == "--check":
        code, problems = keys(), []
        for language, texts in languages.items():
            problems += [f"{language}: no translation for {key!r} ({code[key]})" for key in code if key not in texts]
            problems += [f"{language}: {key!r} is not in the code" for key in texts if key not in code and not key.startswith(INFO)]
        if problems:
            sys.exit("\n".join(problems))
        print(f"{len(code)} texts, translated into: {', '.join(languages)}")
        return
    for language, texts in languages.items():
        folder = Path(sys.argv[1]) / f"{language}.lproj"
        if not folder.is_dir():
            sys.exit(f"{folder} is missing: run scripts/localize.py build first.")
        own = {key: text for key, text in texts.items() if not key.startswith(INFO)}
        (folder / "Fork.strings").write_text("".join(f"{quoted(k)} = {quoted(v)};\n" for k, v in own.items()), encoding="utf-8")
        with (folder / "InfoPlist.strings").open("a", encoding="utf-8") as file:
            file.writelines(f"{quoted(k.removeprefix(INFO))} = {quoted(v)};\n" for k, v in texts.items() if k.startswith(INFO))


if __name__ == "__main__":
    main()
