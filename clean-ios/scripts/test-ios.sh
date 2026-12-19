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
xcodebuild "${args[@]}" test CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=-
