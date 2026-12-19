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
cleanup() {
  local status=$?
  trap - EXIT
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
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
node companion/simulator-e2e.mjs "$harness" "$bridge" "$dir" "$(command -v python3)" >"$dir/server.log" 2>&1 &
server_pid=$!
for _ in {1..60}; do
  [[ ! -f "$dir/ready" ]] || break
  kill -0 "$server_pid"
  sleep 1
done
if [[ ! -f "$dir/ready" ]]; then echo "The HTTPS simulator fixture did not start within 60 seconds" >&2; exit 1; fi
[[ $(curl --noproxy '*' --globoff -sS --cacert "$dir/ca.crt" -o /dev/null -w '%{http_code}' https://[::1]:4443/) == 401 ]]
[[ $(curl --noproxy '*' --globoff -sS --cacert "$dir/ca.crt" -o /dev/null -w '%{http_code}' -X POST https://[::1]:4444/mcp) == 401 ]]
bash scripts/test-ios.sh "platform=iOS Simulator,id=$sim"
python3 - "$dir" <<'PY'
import hashlib, json, pathlib, sys
root = pathlib.Path(sys.argv[1])
events = [json.loads(line) for line in (root / "observed.jsonl").read_text().splitlines()]
assert {"/assets", "/api/chat", "/api/state"} <= {e["route"] for e in events if e["kind"] == "openui"}, events
assert sum(e.get("route") == "/api/state" for e in events if e["kind"] == "openui") >= 10, events
assert [e for e in events if e["kind"] == "mcp-call"] == [{"kind": "mcp-call", "tool": "omjb_status"}], events
assert [e for e in events if e["kind"] == "mcp-status"] == [
    {"kind": "mcp-status", "configured": True, "runs": 2, "observations": 3, "read_only": True}
], events
assert hashlib.sha256((root / "evidence.sqlite").read_bytes()).hexdigest() == (root / "evidence.sha256").read_text()
assert [e for e in events if e["kind"] == "personal-provider"] == [
    {"kind": "personal-provider", "model": "fixture/model", "bearer": True}
], events
print("Verified simulator evidence: real OpenUI assets and API, one approved MCP status call, unchanged SQLite, and one custom-model Bearer request")
PY
