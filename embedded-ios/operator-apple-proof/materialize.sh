#!/bin/bash
set -euo pipefail
test "$GITHUB_REF" = refs/heads/test/ios-native-chat
test "$GITHUB_REPOSITORY" = tjcrims0nx/omh-iOS
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
proof="$GITHUB_WORKSPACE/embedded-ios/operator-apple-proof"; receipt=a2e367acb63cbc8c4885739689dc9565793ea231
(cd "$proof" && shasum -a 256 -c PROOF-SOURCES-SHA256)
for pin in "$receipt" "$EMBEDDED_BASE_SHA"; do git -c credential.helper= fetch --no-tags --depth=1 origin "$pin"; done
dest="$RUNNER_TEMP/receipt-proof"
mkdir "$dest"; git archive "$receipt:embedded-ios/native-expanded" | tar -xf - -C "$dest"
(cd "$dest" && shasum -a 256 -c PROOF-SOURCES-SHA256)
patch="$dest/native-expanded-overlay.patch"
test "$(shasum -a 256 "$patch" | awk '{print $1}')" = ef21d4bf37b6b2dca8a661f89ee2efc95a8f91261a18b72c018a21f94d744e1c
work="$RUNNER_TEMP/OpenMindExpandedSource"
git worktree add --detach "$work" "$EMBEDDED_BASE_SHA"
git -C "$work" apply --index --unidiff-zero "$patch"
test "$(git -C "$work" write-tree)" = 1f13b4d33a52079423508a9d891344a77c9f3fb5
git -C "$work" apply --index "$proof/changes.patch"
test "$(git -C "$work" write-tree)" = "$EMBEDDED_APP_TREE"
test "$(git -C "$work" rev-parse "$EMBEDDED_APP_TREE:clean-ios")" = "$EMBEDDED_CLEAN_TREE"
