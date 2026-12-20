#!/usr/bin/env python3
"""Select a single actual iPhone or iPad type under the pinned simulator runtime."""
import json
import sys

family, version = sys.argv[1:]
if family not in {"iPhone", "iPad"}:
    sys.exit("One Apple mobile family required")
runtime = "com.apple.CoreSimulator.SimRuntime.iOS-" + version.replace(".", "-")
devices = json.load(sys.stdin)["devices"].get(runtime, [])
choices = sorted((d for d in devices if d["isAvailable"] and d["name"].startswith(family + " ")),
                 key=lambda d: (d["name"], d["deviceTypeIdentifier"]))
if not choices:
    sys.exit(f"Missing {family} templates on {runtime}; no runtime fallback")
print(choices[0]["deviceTypeIdentifier"], runtime)
