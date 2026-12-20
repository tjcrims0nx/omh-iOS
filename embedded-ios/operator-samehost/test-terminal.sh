#!/bin/bash
set -euo pipefail
sim="${IOS_EMBEDDED_SIM:?}"; out="$RUNNER_TEMP/terminal-acceptance"; mkdir "$out"
cd "$RUNNER_TEMP/OpenMindExpandedSource/clean-ios"
common=(-project OpenMindEmbedded.xcodeproj -scheme OpenMindEmbedded -destination "platform=iOS Simulator,id=$sim" -derivedDataPath "$RUNNER_TEMP/OpenMindExpandedDerivedData" -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=-)
xcrun simctl ui "$sim" appearance light
case "$(xcrun simctl ui "$sim" appearance | tr '[:upper:]' '[:lower:]')" in *light*) ;; *) echo "Actual simulator Light appearance required";exit 1 ;; esac
xcrun simctl ui "$sim" content_size large
base="-only-testing:OpenMindEmbeddedUITests/OperatorLinuxConsoleTests"
xcodebuild "${common[@]}" -test-timeouts-enabled YES -maximum-test-execution-time-allowance 1080 \
  "$base/testOperatorOnlyLinuxShellInApp" "$base/testForegroundControlsRotationAndBackgroundDiscard" "$base/testActualTenMinuteWatchdogDisposesRunningGuest" \
  -resultBundlePath "$out/Normal.xcresult" test-without-building
xcrun simctl ui "$sim" content_size accessibility-extra-extra-extra-large
case "$(xcrun simctl ui "$sim" content_size)" in *accessibility-extra-extra-extra-large*|*UICTContentSizeCategoryAccessibilityXXXL*) ;; *) exit 1 ;; esac
xcodebuild "${common[@]}" -test-timeouts-enabled YES -maximum-test-execution-time-allowance 1080 \
  "$base/testLargestDynamicTypeAllowsRealConsoleControls" -resultBundlePath "$out/Large.xcresult" test-without-building
for phase in Normal Large; do
 xcrun xcresulttool get test-results tests --path "$out/$phase.xcresult" > "$out/$phase.json"
 xcrun xcresulttool export attachments --path "$out/$phase.xcresult" --output-path "$out/$phase-attachments"
done
python3 - "$out" <<'PY'
import json,sys,hashlib,shutil,re
from collections import Counter
from pathlib import Path
d=Path(sys.argv[1]); names=['testOperatorOnlyLinuxShellInApp','testForegroundControlsRotationAndBackgroundDiscard','testActualTenMinuteWatchdogDisposesRunningGuest','testLargestDynamicTypeAllowsRealConsoleControls']
shots=['01-opt-in','02-real-shell','03-fresh-session','04-landscape-controls','05-background-discard','06-largest-type-controls','07-elapsed-limit','08-readable-light-transcript']
got=Counter(); files={}; expectedphases=[('Normal',set(names[:3])),('Large',set(names[3:]))]
for phase,expected in expectedphases:
    seen=[]; nodes=json.loads((d/(phase+'.json')).read_text())['testNodes']
    while nodes:
        row=nodes.pop();nodes.extend(row.get('children',[]))
        if row.get('nodeType')!='Test Case': continue
        id=row['nodeIdentifier'].removesuffix('()')
        match=[n for n in names if id.endswith('OperatorLinuxConsoleTests/'+n) or id.endswith('OperatorLinuxConsoleTests.'+n)]
        if len(match)!=1 or row['result']!='Passed': raise SystemExit(('Unverified test',id,row['result']))
        seen.append(match[0]);got[match[0]]+=1
    if set(seen)!=expected or len(seen)!=len(expected): raise SystemExit(('Missing or duplicate phase cases',phase,seen))
    a=d/(phase+'-attachments')
    for test in json.loads((a/'manifest.json').read_text()):
        for record in test.get('attachments',[]):
            name=Path(record.get('suggestedHumanReadableName','')).stem
            labels=[s for s in shots if re.fullmatch(re.escape('OperatorTerminal-'+s)+r'(?:[_-][A-Za-z0-9_-]{1,100})?', name)]
            if not labels:continue
            path=a/Path(record['exportedFileName']).name; buf=path.read_bytes()
            if len(labels)!=1 or labels[0] in files or not 1000<=len(buf)<=12_000_000:raise SystemExit(('Duplicate or malformed image',name))
            ext='.png' if buf.startswith(b'\x89PNG\r\n\x1a\n') else '.jpg' if buf.startswith(b'\xff\xd8\xff') else None
            if not ext:raise SystemExit('Image signature invalid')
            files[labels[0]]=('OperatorTerminal-'+labels[0]+ext,buf)
if got!=Counter(names) or set(files)!=set(shots):raise SystemExit(('Incomplete proof',got,list(files)))
e=d/'shareable';e.mkdir()
with (e/'SCREENSHOT-SHA256SUMS').open('w') as h:
    for name,buf in sorted(files.values()):(e/name).write_bytes(buf);h.write(hashlib.sha256(buf).hexdigest()+'  '+name+'\n')
print("Four actual terminal tests and eight allowlisted screenshots verified. This is not a whole-app or real device pass.")
PY
cp "$RUNNER_TEMP/verified-operator/SOURCE.json" "$out/shareable/SOURCE.json"
printf '%s\n' "$EMBEDDED_FAMILY" > "$out/shareable/FAMILY.txt"
