#!/usr/bin/env python3
"""Ban hand-rolled copies of code that now has a single owner.

Rules:
1. `NSTrackingArea(` may only appear in Sources/MyPasteUI/UITheme.swift
   (use `HoverTracking.install(on:)`).
2. A `CGContext(` whose next line is `data: nil,` may only appear in
   Sources/MyPasteCore/BitmapContext.swift (use `BitmapContext.make(...)`).

Usage: python3 scripts/check_patterns.py [repo-root]
Exit code 0 when clean, 1 when a banned copy exists.
"""
import os
import re
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCES = os.path.join(ROOT, "Sources")

TRACKING_OWNER = os.path.join("Sources", "MyPasteUI", "UITheme.swift")
CONTEXT_OWNER = os.path.join("Sources", "MyPasteCore", "BitmapContext.swift")

TRACKING = re.compile(r"\bNSTrackingArea\(")
CONTEXT_OPEN = re.compile(r"\bCGContext\(")
DATA_NIL = re.compile(r"^\s*data:\s*nil,")

findings = []

for base, _, names in os.walk(SOURCES):
    for name in sorted(names):
        if not name.endswith(".swift"):
            continue
        path = os.path.join(base, name)
        relative = os.path.relpath(path, ROOT)
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().splitlines()
        for index, line in enumerate(lines):
            if TRACKING.search(line) and relative != TRACKING_OWNER:
                findings.append((relative, index + 1, "NSTrackingArea( 应改用 HoverTracking.install(on:)"))
            if CONTEXT_OPEN.search(line) and relative != CONTEXT_OWNER:
                for follow in lines[index + 1:index + 3]:
                    if not follow.strip():
                        continue
                    if DATA_NIL.match(follow):
                        findings.append((relative, index + 1, "CGContext(data: nil, …) 应改用 BitmapContext.make(...)"))
                    break

if not findings:
    print("no banned copies found")
    sys.exit(0)

print(f"{len(findings)} banned copy/copies:")
for relative, line, message in findings:
    print(f"  {relative}:{line}  {message}")
sys.exit(1)
