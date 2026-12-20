# Apple SDK preflight only: optional Tern-themed terminal

This is a one-job compiler check. It deliberately does **not** build or download
a Linux guest, link an app, launch a simulator, run XCTest, package an IPA, or
publish/upload anything. The source is the exact reviewed opt-in Tern theme
candidate already staged from `7cd8d4ec`, not a Tern product or renderer.

This packet is isolated by paths on the already-authorized
`test/ios-native-chat` branch at its verified head
`0523b014b7b46633319324ec7250d06a724e9fb1`. A push changing only this
workflow and `embedded-ios/operator-tern-sdk/**` would start the new
one-job SDK preflight. The 16 inherited workflow definitions were checked;
none has a matching trigger for those paths on that branch. In particular,
the already-running same-host operator acceptance workflow uses only its
own exact workflow/packet paths and remains unchanged. Recheck branch head
and filters before any remote changes. No additional checkout, dependency
install, cache, guest build, artifact upload, or API call occurs after
the single required read-only repository checkout.

After a local checkout, verify the immutable source-only packet:
```bash
python3 embedded-ios/operator-tern-sdk/verify-source.py
```

On a prepared Apple Silicon Mac with Xcode and Python 3:
```bash
bash embedded-ios/operator-tern-sdk/sdk-check.sh
```

The compiler checks the existing serial implementation and Swift sources twice:
with the standalone Harness define only, then with the explicit opt-in
`OMH_TERN_THEME_SPIKE` define; both include type checking the actual native
XCTest source. This means availability is checked against Swift deployment
target `arm64-apple-ios16.0-simulator`, not older runtime execution. The iOS 17
accessibility call already has an availability guard. iPhone/iPad use the same
iOS compiler target; per-device execution and screenshot review are separate.

Generated Swift image-pin text is *byte-for-byte* from the existing source-only
[Apple SDK success job](https://github.com/tjcrims0nx/omh-iOS/actions/runs/50650733136/job/156300456883):
the prior returned size, image digest, and code digest are independently
checked. No image is supplied to this check. This packet imports only
the compiler-required source files and exact notices; it does not copy
or stage a boot payload. A new successful job would prove only compiler
compatibility of this slice. It would not make or certify a new IPA.
