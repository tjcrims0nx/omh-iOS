#!/usr/bin/env python3
"""Require exact test identity and two screenshots from that run's sole passed test."""
import json
from pathlib import Path
import shutil
import sys

result_path, attachments_dir, evidence_dir = map(Path, sys.argv[1:])
nodes = list(json.loads(result_path.read_text())["testNodes"])
tests = []
while nodes:
    node = nodes.pop()
    if node.get("nodeType") == "Test Case":
        tests.append((node.get("nodeIdentifier", ""), node.get("result")))
    nodes.extend(node.get("children", []))
suffix = "ExternalTerminalTests/testRealIshKeyboardAndExplicitFilesImport"
if len(tests) != 1 or tests[0][1] != "Passed" or not tests[0][0].rstrip("()").endswith(suffix):
    sys.exit(f"Missing exact 1/1 required passed test: {tests!r}")
names = {"Separate-iSH-operator-session", "Operator-selected-iSH-file-preview"}
manifest = json.loads((attachments_dir / "manifest.json").read_text())
picked = {}
for test in manifest:
    if not test.get("testIdentifier", "").rstrip("()").endswith(suffix):
        continue
    for attachment in test.get("attachments", []):
        name = attachment.get("suggestedHumanReadableName") or ""
        part = Path(attachment.get("exportedFileName", ""))
        for prefix in names:
            if name.startswith(prefix):
                if prefix in picked or part.name != str(part) or part.suffix.lower() != ".png":
                    sys.exit(f"Noncanonical screenshot evidence for {prefix}")
                path = attachments_dir / part
                if path.read_bytes()[:8] != b"\x89PNG\r\n\x1a\n":
                    sys.exit(f"Invalid PNG for {prefix}")
                picked[prefix] = path
if picked.keys() != names:
    sys.exit(f"Missing required screenshots: {sorted(names - picked.keys())}")
evidence_dir.mkdir(exist_ok=True)
for name, path in picked.items():
    shutil.copyfile(path, evidence_dir / (name + ".png"))
print("1/1 genuine external iSH keyboard and explicit Files import passed with required evidence. No in-app terminal verified.")
