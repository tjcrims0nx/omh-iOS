#!/usr/bin/env python3
"""Fail closed unless the exact reviewed source slice and historical pin bytes match."""
import argparse
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parent
EXPECTED_CANDIDATE = "defa54bc74fa421a82abad316530189915dab22a"
EXPECTED_TREE = "b6f1fa780afb6688474f73e0028410b809520101"
PIN_SHA = "bde0c2dc8d367eeee3715058ce8ab92c2226d4e1857b68c48e5a91de1843b5db"
IMAGE_SHA = "e9f7223e422609f8ffe2ff362cbecd8966f6465883483680743965585272e416"
IMAGE_SIZE = 4721952
PROOF_RUN = 50650733136
PROOF_JOB = 156300456883

def enforce(condition, reason):
    if not condition:
        raise SystemExit(reason)

def sha256(data):
    return hashlib.sha256(data).hexdigest()

def blob_id(data):
    return hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest()

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path, nargs="?")
    args = parser.parse_args()
    manifest = json.loads((ROOT / "SOURCE.json").read_text())
    enforce(manifest["candidate"] == EXPECTED_CANDIDATE and manifest["tree"] == EXPECTED_TREE,
            "unexpected source receipt")
    enforce(manifest["pin_receipt"] == dict(run=PROOF_RUN, job=PROOF_JOB, sha256=PIN_SHA,
            image_sha256=IMAGE_SHA, image_size=IMAGE_SIZE), "historical image-pin receipt changed")
    paths = manifest["files"]
    actual = {p.relative_to(ROOT).as_posix() for p in (ROOT / "src").rglob("*")
              if p.is_file() or p.is_symlink()}
    enforce(actual == set(paths), "unexpected or missing staged source")
    for name, ids in paths.items():
        p = ROOT / name
        enforce(not p.is_symlink(), f"unexpected symlink: {name}")
        data = p.read_bytes()
        enforce(sha256(data) == ids["sha256"] and blob_id(data) == ids["git_blob"],
                f"reviewed source changed: {name}")
    view = (ROOT / "src/App/OperatorTerminalGridView.swift").read_text()
    app = (ROOT / "src/App/OperatorLinuxConsole.swift").read_text()
    tests = (ROOT / "src/EmbeddedUITests/OperatorLinuxConsoleTests.swift").read_text()
    host = (ROOT / "src/Tests/OperatorTerminalScreenChecks.swift").read_text()
    enforce(view.startswith("#if OMH_EMBEDDED_GUEST && OMH_NATIVE_TERMINAL_GRID\n"), "grid no longer explicitly opt-in")
    enforce("NativeChatPalette.ink" in view and "NativeChatPalette.accent" in view and
            "TernTerminalBoxDrawing.rectangles(" in view and "grid.accept(frame.output)" in app,
            "real grid, shared colors or box geometry seam changed")
    test_id = "testNativeTerminalGridRendersAndRestoresRealAlternateScreen"
    enforce(tests.count(test_id) == 1 and f"#if OMH_NATIVE_TERMINAL_GRID\n    func {test_id}()" in tests,
            "focused XCTest not under its opt-in condition")
    enforce('print("10/10 native console check groups passed")' in host, "the real host suite is missing")
    # Exactly the source text proved in the Apple job; validates metadata only, never a guest image.
    pin = ("// Generated from the verified resource, not from app/user input.\n"
           "enum OperatorLinuxImagePin {\n"
           f"    static let size = {IMAGE_SIZE}\n"
           f'    static let sha = "{IMAGE_SHA}"\n'
           "}\n").encode()
    enforce(sha256(pin) == PIN_SHA, "reproduced pin source differs from prior CI")
    if args.output:
        with (args.output / "CheckedPin.swift").open("xb") as out:
            out.write(pin)
    print(f"Source receipt verified: {EXPECTED_CANDIDATE}/{EXPECTED_TREE}. Historical pin matches {PROOF_RUN}/{PROOF_JOB}; no image.")
if __name__ == "__main__":
    main()
