#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "Simulator fixture setup failed at line %s (exit %s)\n" "$LINENO" "$?" >&2' ERR
cd "$(dirname "$0")/.."
sim="${1:?iOS simulator UDID required}"
harness="${2:?Pinned Harness checkout required}"
bridge="${3:?Pinned Bridge checkout required}"
[[ $(git -C "$bridge" rev-parse HEAD) == 95f87992ee80aa3db716625878950ebc96f84fa6 ]]
if command -v brew >/dev/null && [[ -x "$(brew --prefix openssl@3)/bin/openssl" ]]; then
  export PATH="$(brew --prefix openssl@3)/bin:$PATH"
fi
dir="$(mktemp -d)"
server_pid=
picker_sim=
cleanup() {
  local status=$?
  trap - EXIT
  # Only ever delete the disposable simulator created by this invocation.
  if [[ ${picker_sim:-} =~ ^[A-Fa-f0-9]{8}(-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}$ && "$picker_sim" != "$sim" ]]; then
    xcrun simctl shutdown "$picker_sim" >/dev/null 2>&1 || true
    xcrun simctl delete "$picker_sim" || { (( status != 0 )) || status=1; }
  fi
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
  if [[ ( -n "${OMH_IPAD_SHARD:-}" || "${OMH_NATIVE_UI_LANE:-0}" == 1 ) && -n "${OMH_SIM_EVIDENCE_PATH:-}" ]]; then
    # Preserve only synthetic evidence. Never upload keys or the runtime state.
    mkdir -p "$OMH_SIM_EVIDENCE_PATH"
    [[ ! -f "$dir/observed.jsonl" ]] || cp "$dir/observed.jsonl" "$OMH_SIM_EVIDENCE_PATH/"
    [[ ! -f "$dir/evidence.sha256" ]] || cp "$dir/evidence.sha256" "$OMH_SIM_EVIDENCE_PATH/sqlite-before.sha256"
    if [[ -f "$dir/evidence.sqlite" ]]; then
      shasum -a 256 "$dir/evidence.sqlite" | cut -d ' ' -f 1 | tr -d '\n' > "$OMH_SIM_EVIDENCE_PATH/sqlite-after.sha256"
    fi
  fi
  if (( status != 0 )); then
    if [[ -f "$dir/server.log" ]]; then cat "$dir/server.log"; fi
    if [[ -f "$dir/observed.jsonl" ]]; then cat "$dir/observed.jsonl"; fi
    xcrun simctl spawn "$sim" log show --last 45m --style compact \
      --predicate 'subsystem == "app.jackfruit686.openmind-harness.clean" AND (category == "TouchProbe" OR category == "BridgeCall")' || true
  fi
  rm -rf "$dir"
  exit "$status"
}
trap cleanup EXIT
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 1 -subj '/CN=OMH Simulator Ephemeral Test CA' \
  -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' \
  -keyout "$dir/ca.key" -out "$dir/ca.crt" >/dev/null 2>&1
openssl req -new -newkey rsa:2048 -nodes -subj '/CN=localhost' -keyout "$dir/server.key" -out "$dir/server.csr" >/dev/null 2>&1
cat > "$dir/ext.cnf" <<'CERT'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:localhost,IP:::1
CERT
openssl x509 -req -in "$dir/server.csr" -CA "$dir/ca.crt" -CAkey "$dir/ca.key" -CAcreateserial \
  -out "$dir/server.crt" -days 1 -sha256 -extfile "$dir/ext.cnf" >/dev/null 2>&1
xcrun simctl keychain "$sim" add-root-cert "$dir/ca.crt"
OMH_BACKDROP_CAPTURE_SIM="$sim" node companion/simulator-e2e.mjs "$harness" "$bridge" "$dir" "$(command -v python3)" >"$dir/server.log" 2>&1 &
server_pid=$!
for _ in {1..60}; do
  [[ ! -f "$dir/ready" ]] || break
  kill -0 "$server_pid"
  sleep 1
done
if [[ ! -f "$dir/ready" ]]; then echo "The HTTPS simulator fixture did not start within 60 seconds" >&2; exit 1; fi
[[ $(curl --noproxy '*' --globoff -sS --cacert "$dir/ca.crt" -o /dev/null -w '%{http_code}' https://[::1]:4443/) == 401 ]]
[[ $(curl --noproxy '*' --globoff -sS --cacert "$dir/ca.crt" -o /dev/null -w '%{http_code}' -X POST https://[::1]:4444/mcp) == 401 ]]
if [[ "${OMH_NATIVE_UI_LANE:-0}" == 1 ]]; then
  [[ -z "${OMH_IPAD_SHARD:-}" ]] || { echo "Native and WebKit suites cannot be mixed" >&2; exit 2; }
  [[ $(git -C "$harness" rev-parse HEAD) == 0f6648944df1a5fb267ed5e16f4042b4bf66d1d9 ]]
  xcodegen generate
  result=${OMH_SIM_RESULT_PATH:?Supply a NEW xcresult path to retain screenshots}
  [[ ! -e "$result" ]] || { echo "Refusing an existing result bundle" >&2; exit 2; }
  picker_case=NativeChatUITests/NativeWorkspaceTests/testAccountPickerFromStandaloneLaunch
  build=(-project OpenMind.xcodeproj -scheme OpenMindNative
         CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=-)
  testing=(-parallel-testing-enabled NO -test-timeouts-enabled YES -maximum-test-execution-time-allowance 1080)

  # A failed picker journey may legitimately leave its own authenticated session
  # behind. Never make a different test depend on cleanup inside that journey.
  xcrun simctl list devices available -j > "$dir/devices.json"
  device_pair=$(python3 - "$dir/devices.json" "$sim" <<'PY'
import json, sys
devices = json.load(open(sys.argv[1]))["devices"]
matches = [(d["deviceTypeIdentifier"], runtime) for runtime, ds in devices.items()
           for d in ds if d["udid"] == sys.argv[2] and d["isAvailable"]]
if len(matches) != 1:
    sys.exit("Cannot establish the original simulator's device type and runtime")
print(*matches[0])
PY
)
  read -r type runtime <<< "$device_pair"
  picker_sim=$(xcrun simctl create "OMH isolated picker" "$type" "$runtime")
  [[ "$picker_sim" =~ ^[A-Fa-f0-9]{8}(-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}$ && "$picker_sim" != "$sim" ]]
  # One simulator at a time: a second booted iPad can contend with XCTest's
  # accessibility service even though only one device is under test. Never
  # stop unrelated simulators or erase either of our disposable identities.
  # Check the actual states, allowing a short bounded shutdown transition.
  require_native_sim_state() {
    python3 - "$sim" "$picker_sim" "$1" <<'PY'
import json, subprocess, sys, time
workspace, picker, expected = sys.argv[1:]
wanted = {
    "workspace": {workspace: "Booted", picker: "Shutdown"},
    "picker": {workspace: "Shutdown", picker: "Booted"},
    "none": {workspace: "Shutdown", picker: "Shutdown"}
}[expected]
def match_snapshot(inventory, wanted):
    devices = [d for ds in inventory["devices"].values() for d in ds]
    states = {d["udid"]: d["state"] for d in devices}
    if len(states) != len(devices) or not wanted.keys() <= states.keys():
        raise ValueError("Expected disposable simulator identity is missing or ambiguous")
    if any(state in {"Booted", "Booting", "Shutting Down"}
           for udid, state in states.items() if udid not in wanted):
        raise ValueError("Unexpected active simulator; refusing concurrent native tests")
    return all(states[udid] == state for udid, state in wanted.items())

deadline = time.monotonic() + 45
while True:
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        sys.exit("Disposable simulator state did not settle: " + expected)
    raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "-j"], timeout=min(8, remaining))
    try:
        matched = match_snapshot(json.loads(raw), wanted)
    except ValueError as error:
        sys.exit(str(error))
    if matched:
        print(f"Verified exclusive simulator state: {expected}")
        break
    time.sleep(min(1, max(0, deadline - time.monotonic())))
PY
  }
  native_stage() {
    local name=$1 start=$SECONDS rc=0
    shift
    printf 'Native stage PRE %s\n' "$name"
    "$@" || rc=$?
    printf 'Native stage POST %s duration=%ss status=%s\n' "$name" "$((SECONDS - start))" "$rc"
    return "$rc"
  }

  native_stage workspace-exclusive-before-build require_native_sim_state workspace
  # Compile once using the original device, before booting the picker.
  native_stage build-for-testing xcodebuild "${build[@]}" -destination "platform=iOS Simulator,id=$sim" build-for-testing
  native_stage workspace-shutdown xcrun simctl shutdown "$sim"
  native_stage both-shutdown-before-picker require_native_sim_state none
  native_stage picker-boot xcrun simctl boot "$picker_sim"
  native_stage picker-bootstatus xcrun simctl bootstatus "$picker_sim" -b
  native_stage picker-exclusive-before-test require_native_sim_state picker
  native_stage picker-trust-fixture xcrun simctl keychain "$picker_sim" add-root-cert "$dir/ca.crt"
  picker_rc=0
  native_stage picker-tests xcodebuild "${build[@]}" "${testing[@]}" -destination "platform=iOS Simulator,id=$picker_sim" \
    "-only-testing:$picker_case" -resultBundlePath "$dir/picker.xcresult" test-without-building || picker_rc=$?
  picker_state_rc=0
  native_stage picker-exclusive-after-test require_native_sim_state picker || picker_state_rc=$?
  stop_rc=0
  native_stage picker-shutdown xcrun simctl shutdown "$picker_sim" || stop_rc=$?
  if (( stop_rc == 0 )); then
    native_stage both-shutdown-before-workspace require_native_sim_state none || stop_rc=$?
  fi
  # The original simulator retains its TLS fixture trust across shutdown.
  # A boot/ownership failure cannot run a second suite, but we retain whatever
  # result exists for diagnosis. Neither a failed nor skipped suite may pass.
  workspace_rc=0
  if (( stop_rc != 0 )); then
    workspace_rc=$stop_rc
  elif native_stage workspace-boot xcrun simctl boot "$sim" &&
       native_stage workspace-bootstatus xcrun simctl bootstatus "$sim" -b &&
       native_stage workspace-exclusive-before-test require_native_sim_state workspace; then
    # Everything except the one case executed above, including future new tests.
    native_stage workspace-tests xcodebuild "${build[@]}" "${testing[@]}" -destination "platform=iOS Simulator,id=$sim" \
      "-skip-testing:$picker_case" -resultBundlePath "$dir/workspace.xcresult" test-without-building || workspace_rc=$?
    workspace_state_rc=0
    native_stage workspace-exclusive-after-test require_native_sim_state workspace || workspace_state_rc=$?
    if (( workspace_rc == 0 )); then workspace_rc=$workspace_state_rc; fi
  else
    workspace_rc=$?
  fi
  if [[ ! -d "$dir/picker.xcresult" || ! -d "$dir/workspace.xcresult" ]]; then
    echo "Incomplete results; preserving whichever diagnostic bundle exists" >&2
    for part in picker workspace; do
      [[ ! -d "$dir/$part.xcresult" ]] || mv "$dir/$part.xcresult" "$result"
    done
    exit 1
  fi
  xcrun xcresulttool merge "$dir/picker.xcresult" "$dir/workspace.xcresult" --output-path "$result"
  printf 'Isolated native suites: picker=%s workspace=%s picker-state=%s shutdown=%s\n' "$picker_rc" "$workspace_rc" "$picker_state_rc" "$stop_rc"
  (( picker_rc == 0 && workspace_rc == 0 && picker_state_rc == 0 && stop_rc == 0 ))
  xcrun xcresulttool get test-results tests --path "$OMH_SIM_RESULT_PATH" > "$dir/native-xc-tests.json"
  python3 scripts/native-test-plan.py "$dir/native-xc-tests.json"
  python3 scripts/native-evidence.py "$dir"
  if [[ -n "${OMH_SIM_EVIDENCE_PATH:-}" ]]; then
    mkdir -p "$OMH_SIM_EVIDENCE_PATH"
    cp "$dir/native-xc-tests.json" "$OMH_SIM_EVIDENCE_PATH/"
  fi
  exit
fi
bash scripts/test-ios.sh "platform=iOS Simulator,id=$sim"
python3 - "$dir" "${OMH_IPAD_SHARD:-}" <<'PY'
import hashlib, json, pathlib, sys
root = pathlib.Path(sys.argv[1])
shard = sys.argv[2]
events = [json.loads(line) for line in (root / "observed.jsonl").read_text().splitlines()]
routes = [e["route"] for e in events if e["kind"] == "openui"]
assert {"/assets", "/api/chat"} <= set(routes), events
if shard in ("", "navigation"):
    assert routes.count("/api/state") >= 10, events
credentials = shard in ("", "credentials")
expected_mcp_call = [{"kind": "mcp-call", "tool": "omjb_status"}]
expected_mcp_status = [
    {"kind": "mcp-status", "configured": True, "runs": 2, "observations": 3, "read_only": True}
]
expected_bearer_request = [{"kind": "personal-provider", "model": "fixture/model", "bearer": True}]
assert [e for e in events if e["kind"] == "mcp-call"] == (expected_mcp_call if credentials else []), events
assert [e for e in events if e["kind"] == "mcp-status"] == (expected_mcp_status if credentials else []), events
assert hashlib.sha256((root / "evidence.sqlite").read_bytes()).hexdigest() == (root / "evidence.sha256").read_text()
assert [e for e in events if e["kind"] == "personal-provider"] == (expected_bearer_request if credentials else []), events
if not shard:
    print("Verified simulator evidence: real OpenUI assets and API, one approved MCP status call, unchanged SQLite, and one custom-model Bearer request")
else:
    print(f"Verified iPad {shard} evidence: real OpenUI assets/API, {routes.count('/api/state')} state reads, unchanged SQLite, and "
          f"{int(credentials)} approved MCP status and {int(credentials)} custom-model Bearer requests")
PY
