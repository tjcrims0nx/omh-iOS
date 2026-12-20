#!/bin/bash
set -euo pipefail
test "$GITHUB_REF" = refs/heads/test/ios-native-chat
test "$GITHUB_REPOSITORY" = tjcrims0nx/omh-iOS
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
proof="$GITHUB_WORKSPACE/embedded-ios/operator-samehost"; receipt=a8682e3cb99904e64b000d06cf02055ad7453304
(cd "$proof" && shasum -a 256 -c PROOF-SOURCES-SHA256)
for pin in "$receipt" "$EMBEDDED_BASE_SHA"; do git -c credential.helper= fetch --no-tags --depth=1 origin "$pin"; done
dest="$RUNNER_TEMP/receipt-proof"
mkdir "$dest"; git archive "$receipt:embedded-ios/native-expanded" | tar -xf - -C "$dest"
(cd "$dest" && shasum -a 256 -c PROOF-SOURCES-SHA256)
patch="$dest/native-expanded-overlay.patch"
test "$(shasum -a 256 "$patch" | awk '{print $1}')" = f63e811f4aaa9a6d29a5605d18e88b2f55b1f90364c06765ee45a376b88e1667
work="$RUNNER_TEMP/OpenMindExpandedSource"
git worktree add --detach "$work" "$EMBEDDED_BASE_SHA"
git -C "$work" apply --index --unidiff-zero "$patch"
test "$(git -C "$work" write-tree)" = 5893f36a253f7c673b416a55476784b6fc43507b
test "$(git -C "$work" rev-parse 5893f36a253f7c673b416a55476784b6fc43507b:ish-arm64)" = 3356fe5a253263eb8a5632337cc9e5c71dcc7a09
git -C "$work" apply --index "$proof/changes.patch"
test "$(git -C "$work" write-tree)" = "$EMBEDDED_APP_TREE"
test "$(git -C "$work" rev-parse "$EMBEDDED_APP_TREE:clean-ios")" = "$EMBEDDED_CLEAN_TREE"
test "$(git -C "$work" rev-parse "$EMBEDDED_APP_TREE:ish-arm64")" = 3356fe5a253263eb8a5632337cc9e5c71dcc7a09
