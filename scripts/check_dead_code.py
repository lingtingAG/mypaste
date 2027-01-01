#!/usr/bin/env python3
"""Report symbols in Sources/ that are declared but never referenced (dead code).

Heuristic: a symbol counts as referenced if its name appears as a word anywhere
in Sources/ or Tests/ besides its own declaration lines. AppKit overrides,
delegate callbacks and protocol witnesses are skipped by an allowlist, because
they are "referenced" by the framework rather than by our code.

Usage: python3 scripts/check_dead_code.py [repo-root]
Exit code 0 when nothing is found, 1 otherwise.
"""
import os
import re
import sys
from collections import defaultdict

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE_DIRS = ["Sources"]
COUNT_DIRS = ["Sources", "Tests"]

ALLOWLIST = {
    # AppKit / protocol witnesses: invoked by the framework, never by name here
    "isFlipped", "canBecomeKey", "canBecomeMain", "errorDescription",
    "drawKnobSlot", "drawKnob", "updateTrackingAreas", "mouseEntered",
    "mouseExited", "mouseDown", "mouseMoved", "scrollWheel", "keyDown",
    "constrainFrameRect", "windowDidResize", "windowWillClose",
    "windowDidChangeScreen", "windowDidChangeBackingProperties",
    "windowDidResignKey", "menuNeedsUpdate", "controlTextDidChange",
    "popoverDidClose",
    "applicationWillFinishLaunching", "applicationDidFinishLaunching",
    "applicationWillTerminate", "applicationShouldTerminate",
    "applicationShouldTerminateAfterLastWindowClosed",
    "applicationShouldHandleReopen", "pasteboardFinishedWithDataProvider",
    "drawSelection", "finish", "body", "id", "init", "main",
    # ScreenCaptureKit 回调：由框架调用，代码里不会按名字引用
    "recordingOutputDidFinishRecording",
}

DECL_FUNC = re.compile(r"\b(?:public |private |internal |static |final |class |override )*func\s+(\w+)")
DECL_TYPE = re.compile(r"\b(?:public |private |internal |final )?(?:struct|class|enum|protocol)\s+(\w+)")
DECL_VAR = re.compile(r"\b(?:public |private |internal |static )*(?:let|var)\s+(\w+)")
WORD = re.compile(r"\b[A-Za-z_]\w*\b")

declarations = defaultdict(list)
occurrences = defaultdict(int)

def swift_files(directories):
    for directory in directories:
        for base, _, names in os.walk(os.path.join(ROOT, directory)):
            for name in sorted(names):
                if name.endswith(".swift"):
                    yield os.path.join(base, name)

for path in swift_files(COUNT_DIRS):
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            for word in WORD.findall(line):
                occurrences[word] += 1

for path in swift_files(SOURCE_DIRS):
    relative = os.path.relpath(path, ROOT)
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    # @main 入口类型由属性隐式引用
    entry_point = "@main" in text
    for index, line in enumerate(text.splitlines(), start=1):
        for regex, kind in ((DECL_FUNC, "func"), (DECL_TYPE, "type"), (DECL_VAR, "var")):
            match = regex.search(line)
            if not match:
                continue
            name = match.group(1)
            if name in ALLOWLIST or name.startswith("test") or "override" in line:
                continue
            if entry_point and kind == "type":
                continue
            declarations[name].append((relative, index, kind))

findings = [
    (name, sites)
    for name, sites in declarations.items()
    if occurrences.get(name, 0) <= len(sites)
]

if not findings:
    print("no dead symbols found")
    sys.exit(0)

print(f"{len(findings)} symbol(s) declared but never referenced:")
for name, sites in sorted(findings, key=lambda item: item[1][0]):
    for relative, index, kind in sites:
        print(f"  {kind:<5} {name:<36} {relative}:{index}")
sys.exit(1)
