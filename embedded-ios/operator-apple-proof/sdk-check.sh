#!/bin/bash
# Compile production and test sources with Apple SDK only; no terminal guest is transferred to this job.
set -euo pipefail
test "$(uname -s)/$(uname -m)" = Darwin/arm64
cd "$RUNNER_TEMP/OpenMindExpandedSource"; test "$(git write-tree)" = "$EMBEDDED_APP_TREE"
python3 - <<'PY'
from pathlib import Path
import os,re,hashlib
sha,size,pin=(os.environ[k] for k in ('IMAGE_SHA','IMAGE_SIZE','PIN_SHA'))
assert re.fullmatch(r'[0-9a-f]{64}',sha) and re.fullmatch(r'[0-9a-f]{64}',pin) and re.fullmatch(r'[1-9][0-9]{5,7}',size) and 262144<=int(size)<=24*1024*1024
# This text must byte-match the independent Linux build; Swift never sees a supplied expression.
text="// Generated from the verified resource, not from app/user input.\nenum OperatorLinuxImagePin {\n    static let size = %d\n    static let sha = \"%s\"\n}\n"%(int(size),sha)
assert hashlib.sha256(text.encode()).hexdigest()==pin
(Path(os.environ['RUNNER_TEMP'])/'CheckedPin.swift').write_text(text)
PY
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path); platform=$(xcrun --sdk iphonesimulator --show-sdk-platform-path)
xcrun --sdk iphonesimulator clang -arch arm64 -isysroot "$sdk" -mios-simulator-version-min=16.0 -std=c11 -fwrapv -O2 -c clean-ios/Embedded/OperatorVM/OMHOperatorVM.c -o "$RUNNER_TEMP/OperatorVM.o"
xcrun --sdk iphonesimulator swiftc -sdk "$sdk" -target arm64-apple-ios16.0-simulator -swift-version 5 -parse-as-library -D OMH_EMBEDDED_GUEST -import-objc-header clean-ios/Embedded/OperatorVM/OMHOperatorVM.h -typecheck clean-ios/App/OperatorLinuxConsole.swift "$RUNNER_TEMP/CheckedPin.swift"
xcrun --sdk iphonesimulator swiftc -sdk "$sdk" -target arm64-apple-ios16.0-simulator -swift-version 5 -parse-as-library -F "$platform/Developer/Library/Frameworks" -I "$platform/Developer/usr/lib" -typecheck clean-ios/EmbeddedUITests/OperatorLinuxConsoleTests.swift
echo "Passed Apple arm64 iOS simulator SDK C compilation and Swift type checking. No app launch, UI execution, terminal-on-device verification or release."
