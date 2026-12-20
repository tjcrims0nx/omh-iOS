#!/bin/bash
set -euo pipefail
fixture="$(mktemp -d "$RUNNER_TEMP/embedded-expanded-models.XXXXXX")"
json_pid=
sse_pid=
cleanup() {
  if [[ -n "$json_pid" ]]; then kill "$json_pid" 2>/dev/null || true; fi
  if [[ -n "$sse_pid" ]]; then kill "$sse_pid" 2>/dev/null || true; fi
  rm -rf "$fixture"
}
trap cleanup EXIT
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 1 -subj '/CN=OMH Expanded Simulator CA' \
  -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' \
  -keyout "$fixture/ca.key" -out "$fixture/ca.crt" >/dev/null 2>&1
openssl req -new -newkey rsa:2048 -nodes -subj '/CN=localhost' -keyout "$fixture/server.key" \
  -out "$fixture/server.csr" >/dev/null 2>&1
printf '%s\n' 'basicConstraints=critical,CA:FALSE' 'keyUsage=critical,digitalSignature,keyEncipherment' \
  'extendedKeyUsage=serverAuth' 'subjectAltName=DNS:localhost,IP:::1' > "$fixture/server.ext"
openssl x509 -req -in "$fixture/server.csr" -CA "$fixture/ca.crt" -CAkey "$fixture/ca.key" \
  -CAcreateserial -sha256 -days 1 -extfile "$fixture/server.ext" -out "$fixture/server.crt" >/dev/null 2>&1
xcrun simctl keychain "$IOS_EMBEDDED_SIM" add-root-cert "$fixture/ca.crt"
proof="$RUNNER_TEMP/receipt-proof"
node "$proof/test-model-json.mjs" "$fixture" > "$fixture/json.log" 2>&1 &
json_pid=$!
node "$proof/sse-model.mjs" "$fixture" > "$fixture/sse.log" 2>&1 &
sse_pid=$!
ready=
for tick in {1..30}; do
  kill -0 "$json_pid"; kill -0 "$sse_pid"
  j=$(curl --noproxy '*' --globoff --silent --max-time 3 --cacert "$fixture/ca.crt" -o /dev/null \
      -w '%{http_code}' 'https://[::1]:4445/' || true)
  s=$(curl --noproxy '*' --globoff --silent --max-time 3 --cacert "$fixture/ca.crt" -o /dev/null \
      -w '%{http_code}' 'https://[::1]:4446/__native-sse/ready' || true)
  if [[ "$j" == 405 && "$s" == 204 ]]; then ready=1; break; fi
  sleep 1
done
test "$ready" = 1
cd clean-ios
derived="$RUNNER_TEMP/OpenMindExpandedDerivedData"
# Build an unfiltered test bundle once. The two runs below select
# disjoint test IDs from the same products and one exact app tree.
xcodebuild -project OpenMindEmbedded.xcodeproj -scheme OpenMindEmbedded \
  -destination "platform=iOS Simulator,id=$IOS_EMBEDDED_SIM" -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- build-for-testing
xcodebuild -project OpenMindEmbedded.xcodeproj -scheme OpenMindEmbedded \
  -destination "platform=iOS Simulator,id=$IOS_EMBEDDED_SIM" -derivedDataPath "$derived" \
  -parallel-testing-enabled NO -test-timeouts-enabled YES \
  -maximum-test-execution-time-allowance 1080 \
  -only-testing:OpenMindEmbeddedUnitTests \
  -only-testing:OpenMindEmbeddedUITests/EmbeddedHarnessTests \
  -only-testing:OpenMindEmbeddedUITests/EmbeddedUXTests \
  -only-testing:OpenMindEmbeddedUITests/EmbeddedHostedSSETests \
  -only-testing:OpenMindEmbeddedUITests/EmbeddedAccessibilityLayoutTests/testEmbeddedSettingsRotateAndStopWithoutExposingShell \
  -resultBundlePath "$RUNNER_TEMP/OpenMindExpanded.xcresult" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- test-without-building
xcrun xcresulttool get test-results tests --path "$RUNNER_TEMP/OpenMindExpanded.xcresult" \
  > "$RUNNER_TEMP/expanded-test-results.json"
python3 - "$fixture/observed.jsonl" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    seen = [json.loads(line) for line in f]
assert seen == [
    {"kind":"authenticated-own-provider","scenario":"reply","synthetic":True},
    {"kind":"authenticated-own-provider","scenario":"stop","synthetic":True},
    {"kind":"authenticated-own-provider-cancelled","scenario":"stop","synthetic":True},
], seen
print("Complete JSON provider remained compatible; its genuine held HTTP response was cancelled.")
PY
node "$proof/verify-sse-evidence.mjs" "$fixture"
# Verify a real simulator-wide accessibility setting, not an app hook.
xcrun simctl ui "$IOS_EMBEDDED_SIM" content_size accessibility-extra-extra-extra-large
selected_size=$(xcrun simctl ui "$IOS_EMBEDDED_SIM" content_size)
case "$selected_size" in
  *accessibility-extra-extra-extra-large*|*UICTContentSizeCategoryAccessibilityXXXL*) ;;
  *) printf 'Unexpected simulator content category: %s\n' "$selected_size"; exit 1 ;;
esac
xcodebuild -project OpenMindEmbedded.xcodeproj -scheme OpenMindEmbedded \
  -destination "platform=iOS Simulator,id=$IOS_EMBEDDED_SIM" -derivedDataPath "$derived" \
  -parallel-testing-enabled NO -test-timeouts-enabled YES \
  -maximum-test-execution-time-allowance 1080 \
  -only-testing:OpenMindEmbeddedUITests/EmbeddedAccessibilityLayoutTests/testEmbeddedLargeTextUsesAccessibleLayout \
  -resultBundlePath "$RUNNER_TEMP/OpenMindExpandedLargeText.xcresult" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- test-without-building
xcrun xcresulttool get test-results tests --path "$RUNNER_TEMP/OpenMindExpandedLargeText.xcresult" \
  > "$RUNNER_TEMP/expanded-large-text-results.json"
python3 "$proof/verify-proof.py" tests "$RUNNER_TEMP/expanded-test-results.json" \
  "$proof/expected-tests.json" "$RUNNER_TEMP/expanded-large-text-results.json"
