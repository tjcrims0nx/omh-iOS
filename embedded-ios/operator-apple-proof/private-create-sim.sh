#!/bin/bash
set -euo pipefail
xcrun simctl list devices available -j > "$RUNNER_TEMP/embedded-devices.json"
choice=$(python3 - "$RUNNER_TEMP/embedded-devices.json" "$EMBEDDED_FAMILY" <<'PY'
import json, sys
runtimes = json.load(open(sys.argv[1]))['devices']
prefix = 'com.apple.CoreSimulator.SimRuntime.iOS-'
for runtime in sorted((r for r in runtimes if r.startswith(prefix)),
                      key=lambda r: tuple(map(int, r[len(prefix):].split('-'))), reverse=True):
    choices = [d for d in runtimes[runtime] if d['isAvailable'] and d['name'].startswith(sys.argv[2] + ' ')]
    if choices:
        print(choices[0]['deviceTypeIdentifier'], runtime)
        sys.exit()
sys.exit('No available required simulator family')
PY
)
read -r type runtime <<< "$choice"
sim=$(xcrun simctl create "OpenMind Expanded $EMBEDDED_FAMILY" "$type" "$runtime")
echo "IOS_EMBEDDED_SIM=$sim" >> "$GITHUB_ENV"
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim" -b
