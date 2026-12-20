# Native terminal grid source checks only

Exact detached app snapshot: defa54bc74fa421a82abad316530189915dab22a; tree b6f1fa780afb6688474f73e0028410b809520101.
Patches: separate from the unfinished same-host bundled operator run
50656329502. The workflow uses the already-authorized public
`test/ios-native-chat` test branch but only its own exact YAML filename
and packet path. It does not launch a simulator, link an iOS executable,
boot/download a guest, publish an artifact, or change an existing IPA.

On an Apple Silicon Mac with Xcode: `bash embedded-ios/operator-grid-sdk/sdk-check.sh`.
The pinned source is type-checked at arm64 iOS 16 in default and explicit
`OMH_NATIVE_TERMINAL_GRID` builds, including both XCTest suites as source.
The exact standalone Swift model/box-drawing regression suite is built
and actually executed as a temporary macOS process. Those checks are not
application or simulator testing. No test traffic, network, or new checkout
is needed after the initial GitHub repository checkout. No tool or privilege
is added to the serial guest.

This is the OMH native, bounded screen model and viewport with an exact-pinned
Tern-derived box drawing fragment, not the complete Tern app or retained renderer.
Shared NativeChatPalette is used rather than Tern colors; ANSI output retains
its distinct palette. The 80x24 render grid stays fixed to avoid a mismatch with
serial devices; touch can pan it or use the native accessible text view.
