#!/bin/bash
# Syntax/type-check iOS source and execute only the standalone model on macOS.
set -euo pipefail
test "$(uname -s)/$(uname -m)" = Darwin/arm64
cd "$(dirname "$0")"
out=$(mktemp -d "${RUNNER_TEMP:-/tmp}/omh-grid-sdk.XXXXXXXX")
python3 verify-source.py "$out"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
platform=$(xcrun --sdk iphonesimulator --show-sdk-platform-path)
host_sdk=$(xcrun --sdk macosx --show-sdk-path)
[[ -d "$sdk" && -d "$platform/Developer/Library/Frameworks" && -d "$host_sdk" ]]
sdk_args=(-sdk "$sdk" -target arm64-apple-ios16.0-simulator -swift-version 5 -parse-as-library -module-cache-path "$out/ModuleCache")
clang_args=(-arch arm64 -isysroot "$sdk" -mios-simulator-version-min=16.0 -std=c11 -fwrapv -fsyntax-only)
model=(src/App/OperatorTerminalScreen.swift src/App/TernTerminalBoxDrawing.swift)
app=(src/App/OperatorLinuxConsole.swift src/App/OperatorTerminalGridView.swift src/App/TernTerminalSurface.swift src/App/NativeChatChrome.swift "${model[@]}" "$out/CheckedPin.swift")
test_sources=(src/EmbeddedUITests/OperatorLinuxConsoleTests.swift)
xcrun --sdk iphonesimulator clang "${clang_args[@]}" src/Embedded/OperatorVM/OMHOperatorVM.c
for variant in baseline native-grid-opt-in; do
  conditions=(-D OMH_EMBEDDED_GUEST)
  if [[ "$variant" = native-grid-opt-in ]]; then conditions+=(-D OMH_NATIVE_TERMINAL_GRID); fi
  xcrun --sdk iphonesimulator swiftc "${sdk_args[@]}" "${conditions[@]}" \
    -import-objc-header src/Embedded/OperatorVM/OMHOperatorVM.h -typecheck "${app[@]}"
  xcrun --sdk iphonesimulator swiftc "${sdk_args[@]}" "${conditions[@]}" \
    -F "$platform/Developer/Library/Frameworks" -I "$platform/Developer/usr/lib" \
    -typecheck "${test_sources[@]}"
  printf 'PASS: %s C/Swift iOS 16 simulator SDK preflight, including XCTest source.\n' "$variant"
done
xcrun --sdk macosx swiftc -sdk "$host_sdk" -swift-version 5 -warnings-as-errors -strict-concurrency=complete \
  "${model[@]}" src/Tests/OperatorTerminalScreenChecks.swift -o "$out/screen-checks"
"$out/screen-checks" | tee "$out/model-output.txt"
grep -Fx '10/10 native console check groups passed' "$out/model-output.txt"
echo 'Scope: Apple iOS SDK source type-check and bounded standalone macOS model tests only. No app linking, guest boot, simulator/XCTest execution, installation, artifacts or IPA.'
