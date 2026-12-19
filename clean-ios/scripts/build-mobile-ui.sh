#!/usr/bin/env bash
set -euo pipefail
scripts="$(cd "$(dirname "$0")" && pwd)"
harness="$(cd "${1:?Pinned Harness checkout required}" && pwd)"
files=(frontend-next/src/App.tsx frontend-next/src/RuntimeView.tsx frontend-next/src/FileTools.tsx)
git -C "$harness" diff --quiet HEAD -- "${files[@]}"
saved="$(mktemp -d)"
for file in "${files[@]}"; do cp "$harness/$file" "$saved/${file##*/}"; done
restore() {
  for file in "${files[@]}"; do cp "$saved/${file##*/}" "$harness/$file"; done
  rm -rf "$saved"
}
trap restore EXIT
python3 "$scripts/mobile-ui-build.py" "$harness"
bash "$scripts/build-ui.sh" "$harness"
