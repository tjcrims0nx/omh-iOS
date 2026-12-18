# OpenMind Harness iOS clean rebuild checkpoint

A new SwiftUI iPhone/iPad host, separate from the existing app and bundle identifier. It opens the current, byte-for-byte upstream OpenUI workspace from an authenticated private HTTPS companion. There is no iSH guest, OpenCode UI, second dashboard, or bundled demo provider. The Swift MCP Bridge is a separate native sheet in the same workspace.

## Pinned components

- OpenMind Harness: `0f6648944df1a5fb267ed5e16f4042b4bf66d1d9`.
- OMH MCP Bridge (Apple client): `95f87992ee80aa3db716625878950ebc96f84fa6`. The vendored package includes its upstream license. Follow upstream OpenMind Harness attribution, including Blackfrost-AI, when distributing the UI.
- The Harness runtime runs on a trusted host, not natively in the phone. Provider keys remain on that host. The phone stores connection credentials in Keychain, not in the web workspace. MCP connections are HTTPS-only with an operator-supplied bearer token; the app filters to the five read-only evidence tools, and tool calls require a one-time native approval. This does not make those tools available to chat automatically.

## Verify

On a host with Node.js 24+, npm, OpenSSL and Git:

```sh
git clone https://github.com/tjcrims0nx/openmind-harness.git ../harness
git -C ../harness checkout --detach 0f6648944df1a5fb267ed5e16f4042b4bf66d1d9
bash scripts/build-ui.sh ../harness
HARNESS_DIR="$(cd ../harness && pwd)" node --test companion/https.test.mjs
```

The TLS integration test launches the actual pinned Harness dashboard, compares the page bytes to its built OpenUI, checks authentication and CSRF, and ensures privileged desktop writes are not exposed. No external service or model is called by that test.

On macOS with an iOS simulator runtime and XcodeGen installed:

```sh
xcrun simctl list devices available
bash scripts/test-ios.sh 'platform=iOS Simulator,id=SIMULATOR_UDID'
```

Run once with an iPhone simulator ID and once with an iPad simulator ID. The tests cover first launch, insecure runtime URL rejection, native bridge sheet and disconnected tool controls. They are not a live Bridge test.

## Connect

Start the pinned Harness dashboard on loopback. Launch `node companion/https.mjs` as a separate process with a trusted TLS certificate and key (`OMH_IPHONE_TLS_CERT` and `OMH_IPHONE_TLS_KEY`) and a private token file (`OMH_IPHONE_TOKEN_FILE`, contents generated with `openssl rand -hex 32`). Both processes use `OMH_DASHBOARD_PORT` (default 4177). The companion itself binds to private loopback by default; for a separate client device, deliberately set `OMH_IPHONE_BIND` to a private interface on a trusted network, with a certificate matching the hostname. Do not expose the loopback dashboard directly. No production endpoint has been provisioned.

Enter the companion’s HTTPS origin and token in Connection. For real bridge acceptance, connect to a separately configured, authenticated Streamable HTTP MCP Bridge over HTTPS, deny a tool call and verify it did not execute, then approve a read-only call and verify the actual result. Test cancel, reconnect, invalid certificate and token denial on the device before release.

This checkpoint exposes chat, state and analysis through the authenticated companion. It intentionally does not expose desktop-only privileged workflow mutations or direct browser-side MCP calls. Conversation persistence, full feature parity, Apple build execution, live provider streaming from the app and on-device MCP are not established by the companion tests. This is source, not an IPA.
