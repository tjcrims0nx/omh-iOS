#!/usr/bin/env bash
set -euo pipefail
scripts="$(cd "$(dirname "$0")" && pwd)"
harness="$(cd "${1:?Pinned Harness checkout required}" && pwd)"
files=(frontend-next/src/App.tsx frontend-next/src/RuntimeView.tsx frontend-next/src/FileTools.tsx frontend-next/src/native-design.css)
git -C "$harness" diff --quiet HEAD -- "${files[@]}"
saved="$(mktemp -d)"
for file in "${files[@]}"; do cp "$harness/$file" "$saved/${file##*/}"; done
restore() {
  for file in "${files[@]}"; do cp "$saved/${file##*/}" "$harness/$file"; done
  rm -rf "$saved"
}
trap restore EXIT
python3 "$scripts/mobile-ui-build.py" "$harness"
printf "\n" >> "$harness/frontend-next/src/native-design.css"
cat "$scripts/mobile-layout.css" >> "$harness/frontend-next/src/native-design.css"
bash "$scripts/build-ui.sh" "$harness"
