#!/usr/bin/env bash
# Test branch only. Detached exact app tree; leave the historical wrapper untouched.
set -euo pipefail
: "${GITHUB_WORKSPACE:?}" "${RUNNER_TEMP:?}"
: "${CANDIDATE_TREE:?}" "${CANDIDATE_CLEAN_TREE:?}" "${TERMINAL_OVERLAY_SHA256:?}"
test "$GITHUB_REF" = refs/heads/test/ios-native-chat
test "$GITHUB_EVENT_NAME" = push
test "$GITHUB_REPOSITORY" = tjcrims0nx/omh-iOS
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
wrapper=16262178f3814e85e7df02faa5f0962c38386dee
base=8cc285b3ffead598baae3f8536141b80ce4174c8
patch1="$RUNNER_TEMP/operator-terminal-baseline.patch"
patch2="$GITHUB_WORKSPACE/operator-terminal/changes.patch"
work="$RUNNER_TEMP/OpenMindOperatorTerminalSource"
git -c credential.helper= fetch --no-tags --depth=1 origin "$wrapper"
git show "$wrapper:embedded-ios/native-overlay.patch" > "$patch1"
test "$(shasum -a 256 "$patch1" | cut -d ' ' -f1)" = d84dac1c31c8611a9e734caaf0ea07806ec463049a3802d215fc36a9724bc2c3
test "$(shasum -a 256 "$patch2" | cut -d ' ' -f1)" = "$TERMINAL_OVERLAY_SHA256"
git -c credential.helper= fetch --no-tags --depth=1 origin "$base"
git worktree add --detach "$work" "$base"
git -C "$work" apply --check --index --unidiff-zero "$patch1"
git -C "$work" apply --index --unidiff-zero "$patch1"
test "$(git -C "$work" rev-parse HEAD)" = "$base"
test "$(git -C "$work" write-tree)" = ae74f6b6e15d78111ffba5037c2caf8ac07ace97
test "$(git -C "$work" rev-parse ae74f6b6e15d78111ffba5037c2caf8ac07ace97:clean-ios)" = 212df1c828aefc6443348a299e8eb728a237e328
git -C "$work" apply --check --index "$patch2"
git -C "$work" apply --index "$patch2"
test "$(git -C "$work" write-tree)" = "$CANDIDATE_TREE"
test "$(git -C "$work" rev-parse "$CANDIDATE_TREE:clean-ios")" = "$CANDIDATE_CLEAN_TREE"
test "$(git -C "$work" rev-parse HEAD:ish-arm64)" = a4d4daf98122953869f158a9241c29ca6fe4db82
git -C "$work" diff --quiet
printf 'Approved baseline: %s (tree ae74f6b6e15d78111ffba5037c2caf8ac07ace97)\nCandidate: %s (clean-ios %s)\n' "$wrapper" "$CANDIDATE_TREE" "$CANDIDATE_CLEAN_TREE"
