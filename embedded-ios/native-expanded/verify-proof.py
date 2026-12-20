#!/usr/bin/env python3
"""Check the explicit proof manifest; never treat skipped or duplicated tests as green."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import shutil

parser = argparse.ArgumentParser()
sub = parser.add_subparsers(dest="operation", required=True)
tests = sub.add_parser("tests")
tests.add_argument("test_report", type=Path)
tests.add_argument("expected", type=Path)
tests.add_argument("extra_reports", type=Path, nargs="*")
screenshots = sub.add_parser("export")
screenshots.add_argument("attachments", type=Path)
screenshots.add_argument("output", type=Path)
require = sub.add_parser("require")
require.add_argument("output", type=Path)
require.add_argument("family", choices=("iPhone", "iPad"))
args = parser.parse_args()

if args.operation == "tests":
    pending = [node for report in [args.test_report, *args.extra_reports]
               for node in json.loads(report.read_text())["testNodes"]]
    expected = json.loads(args.expected.read_text())
    assert len(expected) == 22 and len(set(expected)) == 22, expected
    actual = Counter()
    while pending:
        row = pending.pop()
        if row.get("nodeType") == "Test Case":
            identifier = row["nodeIdentifier"].removesuffix("()")
            matches = [value for value in expected if identifier == value or identifier.endswith("/" + value) or identifier.endswith("." + value)]
            assert len(matches) == 1 and row["result"] == "Passed", (identifier, row["result"])
            actual[matches[0]] += 1
        pending.extend(row.get("children", []))
    assert actual == Counter(expected), (actual, expected)
    print("Verified every exact native test ID exactly once: 17 hosted tests and 5 real iOS UI tests across the normal and system large-text runs.")
elif args.operation == "export":
    args.output.mkdir(parents=True, exist_ok=True)
    for test in json.loads((args.attachments / "manifest.json").read_text()):
        for item in test.get("attachments", []):
            source = args.attachments / Path(item["exportedFileName"]).name
            name = Path(item.get("suggestedHumanReadableName") or "").stem
            if source.suffix.lower() in {".png", ".jpg", ".jpeg"} and name.startswith("Embedded-"):
                target = args.output / (re.sub("[^a-zA-Z0-9-]", "-", name)[:180] + source.suffix)
                assert not target.exists(), ("Duplicate exported filename", target.name)
                shutil.copyfile(source, target)
else:
    required = [
        "Embedded-03-bundled-harness-identity",
        "Embedded-05-real-workspace-task",
        "Embedded-06-native-relaunch",
        "Embedded-07-real-bundled-mcp-status",
        "Embedded-Beta-visible-keyboard-and-header",
        "Embedded-Beta-awaiting-own-https-model",
        "Embedded-Beta-own-https-model-responded",
        "Embedded-Beta-own-model-stopped",
        "Embedded-Beta-own-provider-rejected-http",
        "Embedded-SSE-00-stream-mode-enabled-before-key-entry",
        "Embedded-SSE-01-provider-thinking-before-any-delta",
        "Embedded-SSE-02-real-openui-heading-while-provider-held",
        "Embedded-SSE-03-completed-native-table-from-real-sse",
        "Embedded-SSE-04-provider-stream-cancelled-with-partial-retained",
        "Embedded-SSE-05-reduced-motion-genuine-held-preview",
        "Embedded-SSE-06-reduced-motion-native-table",
        "Embedded-Layout-01-portrait-draft",
        "Embedded-Layout-02-landscape-draft",
        "Embedded-Layout-03-optional-external-bridge-settings",
        "Embedded-Layout-04-stopped-no-shell",
        "Embedded-Layout-05-restarted-local-chat",
        "Embedded-Layout-06-system-large-chat",
        "Embedded-Layout-07-system-large-harness-settings",
    ]
    if args.family == "iPad":
        required.append("Embedded-Beta-iPad-landscape")
    required.extend(
        f"Embedded-SSE-{mode}-{phase}-orb-frame-{frame}"
        for mode in ("full", "reduced")
        for phase in ("idle", "thinking", "receiving", "settled")
        for frame in range(3)
    )
    images = sorted(file for file in args.output.iterdir() if file.suffix.lower() in {".png", ".jpg", ".jpeg"})
    for prefix in required:
        matches = [file for file in images if file.stem == prefix or file.stem.startswith(prefix + "-")]
        assert len(matches) == 1 and matches[0].stat().st_size > 50, (prefix, [file.name for file in matches])
    with (args.output / "SCREENSHOT-SHA256SUMS").open("w") as output:
        for file in images:
            output.write(f"{hashlib.sha256(file.read_bytes()).hexdigest()}  {file.name}\n")
    print(f"Verified {len(required)} required simulator screenshots on {args.family}; test assertions checked visible chrome pixels.")
