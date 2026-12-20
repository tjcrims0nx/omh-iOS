#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodebuild >/dev/null
command -v xcodegen >/dev/null
test "$(cat Vendor/OMHMCP/REVISION)" = 95f87992ee80aa3db716625878950ebc96f84fa6
xcodegen generate
args=(-project OpenMind.xcodeproj -scheme OpenMind -destination "${1:?Supply a bootable iOS Simulator destination}" -parallel-testing-enabled NO)
if [[ -n "${OMH_SIM_RESULT_PATH:-}" ]]; then
  args+=(-resultBundlePath "$OMH_SIM_RESULT_PATH")
fi
shard="${OMH_IPAD_SHARD:-}"
if [[ -z "$shard" ]]; then
  xcodebuild "${args[@]}" test CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=-
  exit
fi

: "${OMH_SIM_RESULT_PATH:?An xcresult bundle is required for the iPad coverage gate}"
: "${OMH_SIM_EVIDENCE_PATH:?A proof directory is required for the iPad coverage gate}"
selection="$(python3 scripts/ipad-test-plan.py select "$shard")"
while IFS= read -r test_id; do
  args+=("-only-testing:$test_id")
done <<< "$selection"
mkdir -p "$OMH_SIM_EVIDENCE_PATH"
printf '%s\n' "$selection" > "$OMH_SIM_EVIDENCE_PATH/planned-tests.txt"
status=0
xcodebuild "${args[@]}" test CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- || status=$?
if xcrun xcresulttool get test-results tests --path "$OMH_SIM_RESULT_PATH" > "$OMH_SIM_EVIDENCE_PATH/xcresult-tests.json"; then
  proof_status=0
  python3 scripts/ipad-test-plan.py verify "$shard" "$OMH_SIM_EVIDENCE_PATH/xcresult-tests.json" || proof_status=$?
else
  proof_status=1
fi
if [[ "$status" != 0 ]]; then exit "$status"; fi
exit "$proof_status"
