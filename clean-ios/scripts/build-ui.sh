#!/usr/bin/env bash
set -euo pipefail
dir="${1:?Usage: bash scripts/build-ui.sh PATH_TO_HARNESS}"
expected=0f6648944df1a5fb267ed5e16f4042b4bf66d1d9
[[ $(git -C "$dir" rev-parse HEAD) == "$expected" ]]
cd "$dir/frontend-next"
npm ci --no-audit --no-fund
npm run build
for f in index.html component-prompt.txt OpenUI-LICENSE.txt; do test -s "dist/$f"; done
