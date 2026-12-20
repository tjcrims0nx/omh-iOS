#!/usr/bin/env bash
set -euo pipefail
cd "$GITHUB_WORKSPACE"
test "$GITHUB_REPOSITORY" = tjcrims0nx/omh-iOS
test "$GITHUB_REF" = refs/heads/test/ios-native-chat
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
proof="$GITHUB_WORKSPACE/embedded-ios/retained-install"
base=8cc285b3ffead598baae3f8536141b80ce4174c8
old=16262178f3814e85e7df02faa5f0962c38386dee
git -c credential.helper= fetch --no-tags --depth=1 origin "$base" "$old"
for kind in old new; do
  wrapper="$old"
  [ "$kind" = old ] || wrapper="$GITHUB_SHA"
  patch="$RUNNER_TEMP/retained-$kind.patch"
  overlay=embedded-ios/native-overlay.patch
  workflow=.github/workflows/native-embedded-ios.yml
  if [ "$kind" = new ]; then
    overlay=embedded-ios/native-expanded/native-expanded-overlay.patch
    workflow=.github/workflows/native-embedded-ios-expanded-proof.yml
  fi
  git show "$wrapper:$overlay" > "$patch"
  git show "$wrapper:$workflow" > "$RUNNER_TEMP/$kind-pins.yml"
  read -r expected_patch expected_tree expected_clean guest runtimehash < <(python3 "$proof/pins.py" "$kind" "$RUNNER_TEMP/$kind-pins.yml")
  test "$(shasum -a 256 "$patch" | cut -d' ' -f1)" = "$expected_patch"
  root="$RUNNER_TEMP/retained-$kind"
  git worktree add --detach "$root" "$base"
  git -C "$root" apply --check --index --unidiff-zero "$patch"
  git -C "$root" apply --index --unidiff-zero "$patch"
  test "$(git -C "$root" write-tree)" = "$expected_tree"
  test "$(git -C "$root" rev-parse "$expected_tree:clean-ios")" = "$expected_clean"
  if [ "$kind" = new ]; then
    test "$(shasum -a 256 "$root/clean-ios/local-runtime/mobile-runtime.mjs" | cut -d' ' -f1)" = "$runtimehash"
    for marker in embedded-open-history embedded-review-history embedded-history-select- embedded-save-history embedded-history-saved-; do
      grep -rF -q -- "$marker" "$root/clean-ios/App" "$root/clean-ios/Embedded"
    done
  fi
  python3 "$proof/pins.py" unpack "$kind" "$RUNNER_TEMP/retained-$kind.zip" "$root/build"
  test "$(shasum -a 256 "$root/build/omh-mobile-root.tar.gz" | cut -d' ' -f1)" = "$guest"
  cp "$proof/RetainedHistoryTests.swift" "$root/clean-ios/EmbeddedUITests/"
  (cd "$root" && bash clean-ios/scripts/build-embedded-ios-libraries.sh iphonesimulator)
  (cd "$root/clean-ios" && xcodegen generate --spec project-embedded.yml && xcodebuild -project OpenMindEmbedded.xcodeproj -scheme OpenMindEmbedded -destination 'generic/platform=iOS Simulator' -derivedDataPath "$RUNNER_TEMP/retained-$kind-dd" CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- build-for-testing)
  printf '%s %s %s %s %s\n' "$kind" "$wrapper" "$expected_tree" "$expected_patch" "$guest" >> "$RUNNER_TEMP/retention-sources.txt"
done
