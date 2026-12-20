#!/usr/bin/env python3
"""Extract only explicit, synthetic fixture screenshots under diagnostic names."""
import json
from pathlib import Path
import shutil
import sys

src, out = map(Path, sys.argv[1:])
test_id = "ExternalTerminalTests/testRealIshKeyboardAndExplicitFilesImport"
names = ("Separate-iSH-operator-session", "Separate-iSH-Files-picker-failure",
         "Operator-selected-iSH-file-preview")
entries = json.loads((src / "manifest.json").read_text())
picked = {}
for test in entries:
    if not test.get("testIdentifier", "").rstrip("()").endswith(test_id):
        continue
    for attachment in test.get("attachments", []):
        label = attachment.get("suggestedHumanReadableName") or ""
        for name in names:
            if not label.startswith(name):
                continue
            fp = Path(attachment.get("exportedFileName") or "")
            if fp.name != str(fp) or fp.suffix.lower() != ".png" or name in picked:
                sys.exit(f"Invalid red-run screenshot metadata: {name}")
            screenshot = src / fp
            if screenshot.is_symlink() or screenshot.read_bytes()[:8] != b"\x89PNG\r\n\x1a\n":
                sys.exit(f"Invalid red-run screenshot file: {name}")
            picked[name] = screenshot
out.mkdir(exist_ok=True)
for name, path in picked.items():
    shutil.copyfile(path, out / ("diagnostic-not-a-pass-" + name + ".png"))
print(f"Preserved {len(picked)} red-run screenshots. These are diagnostics, not an acceptance pass.")
