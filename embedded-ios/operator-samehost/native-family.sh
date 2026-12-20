#!/bin/bash
# Every app, fixture, transcript, screenshot, xcresult & package stays on this host.
set -euo pipefail
family="${1:?}"; [[ "$family" == iPad || "$family" == iPhone ]]; origin="$RUNNER_TEMP"
export RUNNER_TEMP="$origin/family-$family" EMBEDDED_FAMILY="$family";mkdir "$RUNNER_TEMP"
for n in OpenMindExpandedSource receipt-proof verified-operator;do ln -s "$origin/$n" "$RUNNER_TEMP/$n";done
proof="$GITHUB_WORKSPACE/embedded-ios/operator-samehost"; history="$origin/old-receipt-gate";work="$origin/OpenMindExpandedSource"
export GITHUB_ENV="$RUNNER_TEMP/local-sim-id";id=""
cleanup() {
 if [[ "$id" =~ ^[A-Fa-f0-9-]{36}$ ]];then xcrun simctl shutdown "$id" >/dev/null 2>&1 || true;xcrun simctl delete "$id" >/dev/null 2>&1 || true;fi
}
trap cleanup EXIT
bash "$proof/private-create-sim.sh" >"$RUNNER_TEMP/local-create.log" 2>&1
id=$(sed -n 's/^IOS_EMBEDDED_SIM=//p' "$GITHUB_ENV"); [[ "$id" =~ ^[A-Fa-f0-9-]{36}$ ]];export IOS_EMBEDDED_SIM="$id"
cd "$work";set +e
bash "$proof/private-harness-suite.sh" >"$RUNNER_TEMP/local-harness.log" 2>&1; base=$?
bash "$proof/test-terminal.sh" >"$RUNNER_TEMP/local-terminal.log" 2>&1; ops=$?
set -e
# Free simulated RAM before retained-install gate boots its fresh device.
cleanup;id=""
products="$RUNNER_TEMP/OpenMindExpandedDerivedData/Build/Products"
# Verify these actual hostless products, not just a green generic device build.
python3 - "$products" "$origin/verified-operator" <<'PINS'
import hashlib,sys,json
from pathlib import Path
p=Path(sys.argv[1])/'Debug-iphonesimulator/OpenMindEmbedded.app/omh-operator-linux.img';r=json.loads((Path(sys.argv[2])/'SOURCE.json').read_text())['files']['build/omh-operator-linux.img']
assert p.is_file() and not p.is_symlink() and p.stat().st_size==r['size'] and hashlib.sha256(p.read_bytes()).hexdigest()==r['sha256'],'wrong actual simulator product guest'
PINS
set +e
python3 "$history/gate.py" "$family" "$origin/retained-old-dd/Build/Products" "$products" "$RUNNER_TEMP/retained-proof" >"$RUNNER_TEMP/local-retained.log" 2>&1; retained=$?
(
set -e
for result in OpenMindExpanded OpenMindExpandedLargeText; do
 xcrun xcresulttool export attachments --path "$RUNNER_TEMP/$result.xcresult" --output-path "$RUNNER_TEMP/$result-attachments" >/dev/null
 args=();if [[ "$result" = OpenMindExpandedLargeText ]];then args=(--large-text-audit);fi
 python3 "$origin/receipt-proof/verify-proof.py" export "$RUNNER_TEMP/$result-attachments" "$RUNNER_TEMP/approved-baseline-shots" ${args[@]+"${args[@]}"}
done
python3 "$origin/receipt-proof/verify-proof.py" require "$RUNNER_TEMP/approved-baseline-shots" "$family"
) > "$RUNNER_TEMP/local-baseline-shots.log" 2>&1; visuals=$?
set -e
printf '%s gate exits: 22 baseline=%s; four terminal with eight screenshots=%s; retained old and new=%s; validated baseline images=%s.\n' "$family" "$base" "$ops" "$retained" "$visuals"
# Raw XCTest logs may contain traces/test-provider secrets. Emit only allowlisted phase names and integer pass/fail totals.
python3 - "$RUNNER_TEMP" <<'BUCKET'
import collections,json,sys
from pathlib import Path
d=Path(sys.argv[1])
for name,f in [('baseline','expanded-test-results.json'),('largest-type','expanded-large-text-results.json'),('three-terminal','terminal-acceptance/Normal.json'),('largest-terminal','terminal-acceptance/Large.json')]:
 p=d/f
 if not p.is_file(): print(name+' results not produced');continue
 stack=json.loads(p.read_text()).get('testNodes',[]);c=collections.Counter()
 while stack:
  n=stack.pop();stack+=n.get('children',[])
  if n.get('nodeType')=='Test Case':c[n.get('result') if n.get('result') in ('Passed','Failed','Skipped') else 'Other']+=1
 print(name+' '+','.join(k+'='+str(c[k]) for k in ('Passed','Failed','Skipped','Other')))
BUCKET
test "$base" = 0 && test "$ops" = 0 && test "$retained" = 0 && test "$visuals" = 0
