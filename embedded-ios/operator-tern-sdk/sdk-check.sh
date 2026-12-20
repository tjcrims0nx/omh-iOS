#!/bin/bash
# Only source and existing verified image-pin metadata. Never build a guest, archive or run XCTest here.
set -euo pipefail
test "$(uname -s)/$(uname -m)" = Darwin/arm64
cd "$(dirname "$0")"
out=$(mktemp -d "${RUNNER_TEMP:-/tmp}/omh-tern-sdk.XXXXXXXX")
python3 verify-source.py "$out"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
platform=$(xcrun --sdk iphonesimulator --show-sdk-platform-path)
[[ -d "$sdk" && -d "$platform/Developer/Library/Frameworks" ]]
sdk_args=(-sdk "$sdk" -target arm64-apple-ios16.0-simulator -swift-version 5 -parse-as-library -module-cache-path "$out/ModuleCache")
clang_args=(-arch arm64 -isysroot "$sdk" -mios-simulator-version-min=16.0 -std=c11 -fwrapv -fsyntax-only)
app_sources=(src/App/OperatorLinuxConsole.swift src/App/TernTerminalSurface.swift "$out/CheckedPin.swift")
test_sources=(src/EmbeddedUITests/OperatorLinuxConsoleTests.swift)
xcrun --sdk iphonesimulator clang "${clang_args[@]}" src/Embedded/OperatorVM/OMHOperatorVM.c
for variant in baseline tern-opt-in; do
  conditions=(-D OMH_EMBEDDED_GUEST)
  if [[ "$variant" = tern-opt-in ]]; then conditions+=(-D OMH_TERN_THEME_SPIKE); fi
  xcrun --sdk iphonesimulator swiftc "${sdk_args[@]}" "${conditions[@]}" \
    -import-objc-header src/Embedded/OperatorVM/OMHOperatorVM.h -typecheck "${app_sources[@]}"
  xcrun --sdk iphonesimulator swiftc "${sdk_args[@]}" "${conditions[@]}" \
    -F "$platform/Developer/Library/Frameworks" -I "$platform/Developer/usr/lib" \
    -typecheck "${test_sources[@]}"
  printf 'PASS: %s Apple arm64 iOS 16 simulator deployment target source type-check.\n' "$variant"
done
echo 'Scope: C syntax and Swift source type-check only. No executable, guest image, simulator execution, installation or IPA.'
