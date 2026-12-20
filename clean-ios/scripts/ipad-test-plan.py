"""One-pass, exact coverage across the independently booted iPad jobs."""

import argparse
from collections import Counter
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
SHARDS = {
    "navigation": ("testLiveOpenUINavigationAndReconnect",),
    "attachments": (
        "testLiveOpenUIAttachmentMenu",
        "testLiveOpenUIAttachmentMenuAfterExplicitConnect",
        "testLiveOpenUIAttachmentMenuAfterRelaunch",
    ),
    "credentials": (
        "testLiveBridgeDenialApprovalAndReconnect",
        "testLiveOpenUIUsesPersonalModelProvider",
    ),
    "startup-chat": (
        "testFreshLaunchShowsOneWorkspaceAndNativeBridgeSettings",
        "testLiveOpenUIPromptSuggestionAndNewChat",
        "testRejectsInsecureRuntimeURL",
        "testStartupFailureAndRetryWaitForMountedOpenUI",
    ),
}

def validate_plan():
    swift = (ROOT / "clean-ios/UITests/WorkspaceTests.swift").read_text()
    tests = Counter(re.findall(r"(?m)^\s*func (test\w+)\(", swift))
    jobs = (ROOT / ".github/workflows/clean-ios-simulator.yml").read_text()
    lanes = Counter(re.findall(r"(?m)^\s*shard: ([a-z-]+)\s*$", jobs))
    planned = Counter(name for names in SHARDS.values() for name in names)
    if not tests or tests != planned or any(n != 1 for n in planned.values()):
        raise SystemExit(f"iPad test-plan mismatch: registered={tests}; planned={planned}")
    if lanes != Counter(SHARDS.keys()):
        raise SystemExit(f"iPad workflow jobs do not match the declared shards: {lanes}")

def cases(nodes):
    for node in nodes:
        if node.get("nodeType") == "Test Case":
            yield node
        else:
            yield from cases(node.get("children", []))

def verify(shard, path):
    root = json.loads(path.read_text())
    actual = Counter()
    failures = []
    for node in cases(root["testNodes"]):
        key = node["nodeIdentifier"]
        match = re.fullmatch(r"(?:(?:OpenMindUITests/)?WorkspaceTests/)?(test\w+)(?:\(\))?", key)
        if not match:
            raise SystemExit(f"Unexpected iPad XCTest identifier: {key}")
        actual[match[1]] += 1
        if node.get("result") != "Passed":
            failures.append((key, node.get("result")))
    expected = Counter(SHARDS[shard])
    if actual != expected or failures:
        raise SystemExit(f"iPad {shard} must pass its exact tests once: expected={expected}; actual={actual}; nonpass={failures}")
    print(f"Verified iPad {shard}: {sum(actual.values())} exact tests passed once; none skipped")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    for action in ("select", "verify"):
        command = actions.add_parser(action)
        command.add_argument("shard", choices=SHARDS)
        if action == "verify":
            command.add_argument("result", type=Path)
    args = parser.parse_args()
    validate_plan()
    if args.action == "select":
        print(*(f"OpenMindUITests/WorkspaceTests/{name}" for name in SHARDS[args.shard]), sep="\n")
    else:
        verify(args.shard, args.result)

if __name__ == "__main__":
    main()
