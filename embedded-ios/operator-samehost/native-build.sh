#!/bin/bash
set -euo pipefail
scope="$RUNNER_TEMP"; repo="$GITHUB_WORKSPACE"; proof="$repo/embedded-ios/operator-samehost"
work="$scope/OpenMindExpandedSource"; receipt=a8682e3cb99904e64b000d06cf02055ad7453304
test "$(git -C "$work" write-tree)" = "$EMBEDDED_APP_TREE"
history="$scope/old-receipt-gate"; mkdir "$history"
git -C "$repo" archive "$receipt:embedded-ios/retained-install" | tar -xf - -C "$history"
(cd "$history";shasum -a256 -c "$proof/RETENTION-SHA256";python3 -B -m unittest -q test_gate)
base="$EMBEDDED_BASE_SHA"; old=16262178f3814e85e7df02faa5f0962c38386dee
git -C "$repo" -c credential.helper= fetch --no-tags --depth=1 origin "$old"
git -C "$repo" show "$old:embedded-ios/native-overlay.patch" > "$scope/old.patch"
git -C "$repo" show "$old:.github/workflows/native-embedded-ios.yml" > "$scope/old-pins.yml"
git -C "$repo" show "$receipt:.github/workflows/native-embedded-ios-expanded-proof.yml" > "$scope/new-pins.yml"
read -r op ot oc og _ < <(python3 "$history/pins.py" old "$scope/old-pins.yml")
read -r np nt nc ng rt < <(python3 "$history/pins.py" new "$scope/new-pins.yml")
test "$nt" = 5893f36a253f7c673b416a55476784b6fc43507b
test "$nc" = 29e5d55a1078a5cb0ac7d7dbe1735c01140d6f4e
test "$np" = f63e811f4aaa9a6d29a5605d18e88b2f55b1f90364c06765ee45a376b88e1667
test "$ng" = "$EMBEDDED_GUEST_SHA256"
test "$(shasum -a256 "$work/clean-ios/local-runtime/mobile-runtime.mjs" | cut -d' ' -f1)" = "$rt"
for marker in embedded-open-history embedded-review-history embedded-history-select- embedded-save-history embedded-history-saved-; do
 grep -rF -q -- "$marker" "$work/clean-ios/App" "$work/clean-ios/Embedded"
done
test "$(shasum -a256 "$scope/old.patch" | cut -d' ' -f1)" = "$op"
prior="$scope/old-app"; git -C "$repo" worktree add --detach "$prior" "$base"
git -C "$prior" apply --check --index --unidiff-zero "$scope/old.patch"
git -C "$prior" apply --index --unidiff-zero "$scope/old.patch"
test "$(git -C "$prior" write-tree)" = "$ot";test "$(git -C "$prior" rev-parse "$ot:clean-ios")" = "$oc"
python3 "$history/pins.py" unpack old "$scope/retained-old.zip" "$prior/build"
python3 "$history/pins.py" unpack new "$scope/retained-new.zip" "$work/build"
test "$(shasum -a256 "$prior/build/omh-mobile-root.tar.gz" | cut -d' ' -f1)" = "$og"
cp "$history/RetainedHistoryTests.swift" "$prior/clean-ios/EmbeddedUITests/"
cp "$history/RetainedHistoryTests.swift" "$work/clean-ios/EmbeddedUITests/"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
brew install meson ninja lld libarchive xcodegen
export PATH="$(brew --prefix lld)/bin:$PATH"
# New tree is separate from the old product. Verify pinned inputs before any generated image/pin is installed.
(cd "$work";bash "$proof/private-build.sh")
(cd "$prior";bash clean-ios/scripts/build-embedded-ios-libraries.sh iphonesimulator)
(cd "$prior/clean-ios";xcodegen generate --spec project-embedded.yml && xcodebuild -project OpenMindEmbedded.xcodeproj -scheme OpenMindEmbedded -destination 'generic/platform=iOS Simulator' -derivedDataPath "$scope/retained-old-dd" CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- build-for-testing)
