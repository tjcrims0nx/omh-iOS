#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
rev=95f87992ee80aa3db716625878950ebc96f84fa6
if [[ $# -eq 1 ]]; then
  checkout="$1"
else
  checkout="$(mktemp -d)"
  trap 'rm -rf "$checkout"' EXIT
  git -C "$checkout" init -q
  git -C "$checkout" fetch -q --depth=1 https://github.com/tjcrims0nx/omh-mcp-bridge.git "$rev"
  git -C "$checkout" checkout -q --detach FETCH_HEAD
fi
[[ $(git -C "$checkout" rev-parse HEAD) == "$rev" ]]
git -C "$checkout" diff --quiet HEAD -- mobile/ios LICENSE test-vectors/tokens.json
test ! -e "$root/Vendor/OMHMCP"
mkdir -p "$root/Vendor/OMHMCP"
git -C "$checkout" archive "$rev" mobile/ios | tar -x --strip-components=2 -C "$root/Vendor/OMHMCP"
git -C "$checkout" show "$rev:LICENSE" > "$root/Vendor/OMHMCP/LICENSE"
printf '%s\n' "$rev" > "$root/Vendor/OMHMCP/REVISION"
mkdir -p "$root/test-vectors"
git -C "$checkout" show "$rev:test-vectors/tokens.json" > "$root/test-vectors/tokens.json"
