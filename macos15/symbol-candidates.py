#!/usr/bin/env python3
"""Prints every string in the Swift sources that could name an SF Symbol, one per line.

Most are not symbols: macos15/symbols.swift keeps the ones that are.
"""
import re
from pathlib import Path

LITERAL = re.compile(r'"([a-z0-9]+(?:\.[a-z0-9]+)*)"')
names = set()
for path in Path(__file__).resolve().parents[1].joinpath("Sources").rglob("*.swift"):
    names.update(LITERAL.findall(path.read_text(encoding="utf-8", errors="replace")))
print("\n".join(sorted(names)))
