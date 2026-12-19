# OpenMind Harness iOS clean rebuild checkpoint

A new SwiftUI iPhone/iPad host, separate from the existing app and bundle identifier. It opens the current upstream OpenUI workspace with an iOS companion build mode from an authenticated private HTTPS companion. There is no iSH guest, OpenCode UI, second dashboard, or bundled demo provider. The Swift MCP Bridge is a separate native sheet in the same workspace.

The mobile companion applies the pinned desktop OpenUI palette, chat chrome and responsive layout on both screen sizes. The native launch panel reports HTTPS workspace connection status; it is not a shell or a local Linux guest.

## Pinned components

- OpenMind Harness: `0f6648944df1a5fb267ed5e16f4042b4bf66d1d9`.
- OMH MCP Bridge (Apple client): `95f87992ee80aa3db716625878950ebc96f84fa6`. The vendored package includes its upstream license. Follow upstream OpenMind Harness attribution, including Blackfrost-AI, when distributing the UI.
- The Harness runtime runs on a trusted host, not natively in the phone. Provider keys remain on that host. The phone stores connection credentials in Keychain, not in the web workspace. MCP connections are HTTPS-only with an operator-supplied bearer token; the app filters to the five read-only evidence tools, and tool calls require a one-time native approval. This does not make those tools available to chat automatically.

## Verify

On a host with Node.js 24+, npm, OpenSSL and Git:

```sh
git clone https://github.com/tjcrims0nx/openmind-harness.git ../harness
git -C ../harness checkout --detach 0f6648944df1a5fb267ed5e16f4042b4bf66d1d9
bash scripts/build-mobile-ui.sh ../harness
HARNESS_DIR="$(cd ../harness && pwd)" node --test companion/https.test.mjs
```

The TLS integration test launches the actual pinned Harness dashboard, compares the page bytes to its built OpenUI, checks authentication and CSRF, and ensures privileged desktop writes are not exposed. No external service or model is called by that test.

On macOS with an iOS simulator runtime and XcodeGen installed, use a disposable simulator and a pinned Bridge checkout:

```sh
git clone https://github.com/tjcrims0nx/omh-mcp-bridge.git ../bridge
git -C ../bridge checkout --detach 95f87992ee80aa3db716625878950ebc96f84fa6
npm ci --prefix ../bridge
xcrun simctl list devices available
```

Set `SIMULATOR_UDID` to a disposable iPhone or iPad UUID, boot it with `xcrun simctl boot "$SIMULATOR_UDID"`, and run:

```sh
xcrun simctl bootstatus "$SIMULATOR_UDID" -b
bash scripts/test-simulator-live.sh "$SIMULATOR_UDID" "$(cd ../harness && pwd)" "$(cd ../bridge && pwd)"
```

Repeat for the other device family. The runner installs a one-day local CA into the disposable simulator, runs the real UI and SQLite-backed MCP process on loopback, and asserts that denial plus approval triggered exactly one read-only query. It does not call a model provider or access production data.

## Connect

Start the pinned Harness dashboard on loopback. Launch `node companion/https.mjs` as a separate process with a trusted TLS certificate and key (`OMH_IPHONE_TLS_CERT` and `OMH_IPHONE_TLS_KEY`) and a private token file (`OMH_IPHONE_TOKEN_FILE`, contents generated with `openssl rand -hex 32`). Both processes use `OMH_DASHBOARD_PORT` (default 4177). The companion itself binds to private loopback by default; for a separate client device, deliberately set `OMH_IPHONE_BIND` to a private interface on a trusted network, with a certificate matching the hostname. Do not expose the loopback dashboard directly. No production endpoint has been provisioned.

Serve the mobile companion build, not the stock browser build. Enter the companion’s HTTPS origin and token in Connection. For real bridge acceptance, connect to a separately configured, authenticated Streamable HTTP MCP Bridge over HTTPS, deny a tool call and verify it did not execute, then approve a read-only call and verify the actual result. Test cancel, reconnect, invalid certificate and token denial on the device before release.

This checkpoint exposes chat, state and analysis through the authenticated companion. It intentionally does not expose desktop-only privileged workflow mutations or direct browser-side MCP calls. Conversation persistence, full feature parity, live provider streaming, physical-device camera and file selection, and on-device MCP are not established by the simulator sweep. This is source, not an IPA.

### Bring your own model provider

In the iOS app, open **Model**, enter your provider's complete HTTPS URL ending in `/chat/completions`, its model ID, and its Bearer key. Save, then choose **Custom API** in the same OpenUI chat composer. The phone sends the selected chat directly to that URL. The key is stored in the device Keychain and is not sent to the Harness companion, the MCP Bridge, or the embedded webpage. The custom connection currently supports text chat only and does not send credentials on redirects. Removing the provider deletes its Keychain record.
