#!/usr/bin/env python3
"""Ban hand-rolled copies of code that now has a single owner.

Rules:
1. `NSTrackingArea(` may only appear in Sources/MyPasteUI/UITheme.swift
   (use `HoverTracking.install(on:)`).
2. A `CGContext(` whose next line is `data: nil,` may only appear in
   Sources/MyPasteCore/BitmapContext.swift (use `BitmapContext.make(...)`).
3. Sources/MyPasteUI/EditorToolbarView.swift and
   Sources/MyPasteUI/StatusMenuPanel.swift must not build colours or corner
   radii by hand: `NSColor(`, `withAlphaComponent`, `calibratedWhite`,
   `calibratedRed`, `srgbRed` and numeric corner-radius literals belong in
   Sources/MyPasteUI/UITheme.swift (theme tokens / shared appearance constants).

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

# 主题外观必须走 UITheme 令牌的文件
APPEARANCE_FILES = {
    os.path.join("Sources", "MyPasteUI", "EditorToolbarView.swift"),
    os.path.join("Sources", "MyPasteUI", "StatusMenuPanel.swift"),
}
APPEARANCE_BANS = [
    (re.compile(r"\bNSColor\("), "NSColor( 构造应改用 UITheme 令牌或共享外观常量"),
    (re.compile(r"\bwithAlphaComponent\b"), "withAlphaComponent 应改用 UITheme 令牌或共享外观常量"),
    (re.compile(r"\bcalibratedWhite\b"), "calibratedWhite 应改用 UITheme 令牌或共享外观常量"),
    (re.compile(r"\bcalibratedRed\b"), "calibratedRed 应改用 UITheme 令牌或共享外观常量"),
    (re.compile(r"\bsrgbRed\b"), "srgbRed 应改用 UITheme 令牌或共享外观常量"),
    (
        re.compile(r"\b(?:x|y|corner)(?:Radius|Width|Height)\s*[:=]\s*-?[0-9]"),
        "圆角字面量应改用 UITheme 令牌或共享外观常量",
    ),
]
# 显式白名单：(文件, 行内容去空白后的完整文本) -> 保留理由。
# 只放「不是主题外观、无法令牌化」的字面量；新增条目必须同时在 PR 里写明理由。
APPEARANCE_WHITELIST = {}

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
            if relative in APPEARANCE_FILES:
                stripped = "".join(line.split())
                for pattern, message in APPEARANCE_BANS:
                    if not pattern.search(line):
                        continue
                    if (relative, stripped) in APPEARANCE_WHITELIST:
                        continue
                    findings.append((relative, index + 1, message))

if not findings:
    print("no banned copies found")
    sys.exit(0)

print(f"{len(findings)} banned copy/copies:")
for relative, line, message in findings:
    print(f"  {relative}:{line}  {message}")
sys.exit(1)
