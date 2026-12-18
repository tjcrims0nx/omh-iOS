# Checkpoint verification

- Canonical Harness OpenUI: `npm ci` with writable npm cache, TypeScript and Vite production build succeeded.
- Actual pinned Harness behind the private TLS companion: `node --test companion/https.test.mjs`, 4 passed, 0 failed, 0 skipped, including the parent test.
- Pinned upstream MCP Bridge Node suite: `TEST_PYTHON=$(command -v python3) npm test`, 32 passed, 0 failed, 0 skipped. This is a Bridge-level result, not proof of integrated iOS behavior.
- Source checks: Node syntax, shell syntax, pinned-SDK vendoring and ZIP integrity.
- Not run: Apple compiler, signed/unsigned IPA build, iPhone and iPad simulator UI tests, device install, real provider chat through the native app, and a live authenticated MCP endpoint through the native app.
