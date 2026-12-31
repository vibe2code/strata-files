#!/usr/bin/env python3
"""Writes the notes of a macOS 15 release: how to install it, then upstream's notes for that version.

    python3 macos15/release-notes.py VERSION BUILD MINIMUM_MACOS UPSTREAM_NOTES.md
"""
import sys
from pathlib import Path

UPSTREAM = "https://github.com/cristipufu/strata-files"


def notes(version, build, minimum, upstream_notes):
    lines = [
        f"An unofficial build of [Strata Files {version}]({UPSTREAM}/releases/tag/v{version}) for macOS {minimum} and "
        f"later on Apple silicon (build {build}). The official app needs macOS 26.",
        "",
        "**First install.** Open `Strata.dmg` and drag Strata Files to Applications. Apple hasn't notarized this "
        "build, so macOS refuses the first launch: open System Settings → Privacy & Security, scroll to the message "
        "about Strata Files and click Open Anyway. Or remove the download mark in Terminal:",
        "",
        "```sh",
        'xattr -dr com.apple.quarantine "/Applications/Strata Files.app"',
        "```",
        "",
        "**Updates.** Installed copies update themselves from this repository: Strata Files ▸ Check for Updates…",
        "",
    ]
    path = Path(upstream_notes)
    if path.is_file():
        lines += ["---", "", path.read_text(encoding="utf-8").strip(), ""]
    return "\n".join(lines)


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    sys.stdout.write(notes(*sys.argv[1:]))
