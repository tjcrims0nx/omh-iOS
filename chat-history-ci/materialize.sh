#!/usr/bin/env bash
set -euo pipefail
cd "$GITHUB_WORKSPACE"
test "$GITHUB_REF" = refs/heads/test/ios-native-chat
test "$GITHUB_REPOSITORY" = tjcrims0nx/omh-iOS
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
wrapper=82a4e3537a18f4b332c32d0112fc882f489f5c58
base=8cc285b3ffead598baae3f8536141b80ce4174c8
p="$RUNNER_TEMP/chat-history-pins"; w="$RUNNER_TEMP/chat-history-forward-app"
git -c credential.helper= fetch --no-tags --depth=1 origin "$wrapper" "$base"
test "$(git rev-parse "$wrapper^{tree}")" = 3d7d0a722a78d98c734d7fd9562912f178042d9e
git worktree add --detach "$p" "$wrapper"
(cd "$p/embedded-ios/native-expanded" && shasum -a 256 -c PROOF-SOURCES-SHA256)
existing="$p/embedded-ios/native-expanded/native-expanded-overlay.patch"
test "$(shasum -a 256 "$existing" | cut -d' ' -f1)" = 374721c5530e3a767a8c66bac08e456a2bbe2f18d4c250263332be110fc184a2
forward="$GITHUB_WORKSPACE/chat-history-ci/forward-overlay.patch"
test "$(shasum -a 256 "$forward" | cut -d' ' -f1)" = ff3de7e7942e4095560c8802f3be4acb40ad610052bbf12a8709424781eeba4b
git worktree add --detach "$w" "$base"
git -C "$w" apply --index --unidiff-zero "$existing"
test "$(git -C "$w" write-tree)" = 2651b1f94f07bf4598e56b8b9ec815da67b9b0a0
git -C "$w" apply --check --index --unidiff-zero "$forward"
git -C "$w" apply --index --unidiff-zero "$forward"
test "$(git -C "$w" write-tree)" = f313abdd97563ea646cea2941a25c82c0efac71b
test "$(git -C "$w" rev-parse f313abdd97563ea646cea2941a25c82c0efac71b:clean-ios)" = aae3ac9a931f6ae1487678b864ba342217094669
test "$(shasum -a 256 "$w/clean-ios/local-runtime/mobile-runtime.mjs" | cut -d' ' -f1)" = 9a9924b2f69aa885225c4bd431c9fa45f0981eea6cb7e048832fd1532f37e423
printf 'wrapper=%s\nworkflow=%s\napp=%s\nclean=%s\nguest=%s\nfamily=%s\n' "$wrapper" "$GITHUB_SHA" \
  f313abdd97563ea646cea2941a25c82c0efac71b aae3ac9a931f6ae1487678b864ba342217094669 \
  c234f3479dc2736258006128d40532d0209754497784dbfd2aae28f1b9983ec9 "$FAMILY" > "$RUNNER_TEMP/chat-history-source-receipt.txt"
