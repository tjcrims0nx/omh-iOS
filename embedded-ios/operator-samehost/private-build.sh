#!/bin/bash
set -euo pipefail
test "$(uname -m)" = arm64
test "$(cat build/embedded-app-source.txt)" = "$EMBEDDED_GUEST_SOURCE_TREE"
test "$(cat build/embedded-workflow-source.txt)" = "$EMBEDDED_GUEST_WORKFLOW_SHA"
printf '%s\n' OMH_GUEST_STATUS_PROOF_V2_PASS OMH_GUEST_RUNTIME_SMOKE_V2_PASS | cmp - build/omh-mobile-root.tar.gz.proof
test "$(cat build/embedded-runtime-source.sha256)" = "9a9924b2f69aa885225c4bd431c9fa45f0981eea6cb7e048832fd1532f37e423"
test "$(shasum -a 256 clean-ios/local-runtime/mobile-runtime.mjs | cut -d' ' -f1)" = "9a9924b2f69aa885225c4bd431c9fa45f0981eea6cb7e048832fd1532f37e423"
test "$(tr -d '[:space:]' < build/omh-mobile-root.tar.gz.sha256)" = "$EMBEDDED_GUEST_SHA256"
test "$(shasum -a 256 build/omh-mobile-root.tar.gz | cut -d' ' -f1)" = "$EMBEDDED_GUEST_SHA256"
proof="$RUNNER_TEMP/receipt-proof"
cp "$proof/EmbeddedUXTests.swift" "$proof/EmbeddedHostedSSETests.swift" \
  "$proof/EmbeddedAccessibilityLayoutTests.swift" clean-ios/EmbeddedUITests/
cp clean-ios/NativeUITests/NativeOrbEvidence.swift clean-ios/EmbeddedUITests/
test "$(git write-tree)" = "$EMBEDDED_APP_TREE"
git diff --exit-code -- clean-ios/App clean-ios/Embedded clean-ios/project-embedded.yml
test "$(git write-tree)" = "$EMBEDDED_APP_TREE"
for k in brew meson ninja xcodegen; do command -v "$k"; done
export PATH="$(brew --prefix lld)/bin:$PATH"
bash clean-ios/scripts/build-embedded-ios-libraries.sh iphonesimulator
candidate="$RUNNER_TEMP/verified-operator"
python3 clean-ios/operator-source/make-pin.py "$candidate/build/omh-operator-linux.img" "$RUNNER_TEMP/CheckedPin.swift"
cmp "$RUNNER_TEMP/CheckedPin.swift" "$candidate/build/OperatorLinuxImagePin.swift"
cp "$RUNNER_TEMP/CheckedPin.swift" clean-ios/App/OperatorLinuxImagePin.swift
cp "$candidate/build/omh-operator-linux.img" build/omh-operator-linux.img
cd clean-ios
xcodegen generate --spec project-embedded.yml
