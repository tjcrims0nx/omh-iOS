#!/usr/bin/env python3
"""Fail closed unless the exact reviewed source slice and historical pin bytes match."""
import argparse
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parent
EXPECTED_CANDIDATE = "7cd8d4ec8cb0c6267f6d608b20f0689a274faf70"
EXPECTED_TREE = "c7eb48be3c219dca3f09b3ee8bc2e8535ada4b57"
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
    opt_in = (ROOT / "src/App/TernTerminalSurface.swift").read_text()
    app = (ROOT / "src/App/OperatorLinuxConsole.swift").read_text()
    tests = (ROOT / "src/EmbeddedUITests/OperatorLinuxConsoleTests.swift").read_text()
    enforce(opt_in.startswith("#if OMH_EMBEDDED_GUEST && OMH_TERN_THEME_SPIKE\n"), "opt-in view gate changed")
    enforce(app.count("#if OMH_TERN_THEME_SPIKE") == 1 and "                    #else\n                    ScrollViewReader" in app,
            "legacy default view not retained")
    test_id = "testTernNativeTerminalThemeStillRunsTheBundledGuest"
    enforce(tests.count(test_id) == 1 and
            f"#if OMH_TERN_THEME_SPIKE\n    func {test_id}()" in tests and
            re.search(r"    #if OMH_TERN_THEME_SPIKE\n(?:(?!    #endif)[\s\S])*?\n    #endif\n", tests),
            "focused XCTest is not contained in the opt-in gate")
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
