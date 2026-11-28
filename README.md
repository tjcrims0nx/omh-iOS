# omh-iOS — OpenMind Harness for iOS / iPadOS

The iOS / iPad app that runs the [OpenMind Harness](https://github.com/tjcrims0nx/openmind-harness) (OpenCode) inside an iSH Linux guest on your iPhone or iPad. The guest image packages the pinned, tested OMH runtime, providers, MCP adapters, dashboard, and Linux-only Bubblewrap diagnostic. It is packaged as an unsigned IPA you sign yourself. Linux isolation is available only if the emulated kernel actually supports Bubblewrap namespace mounts; unsupported iSH kernels fail closed.

## Beta release — v0.1.0-beta.3

**[v0.1.0-beta.3](https://github.com/tjcrims0nx/omh-iOS/releases/tag/v0.1.0-beta.3)** — unsigned IPA, built from `7a5ad32` (PR #9). Native SwiftUI dashboard (black/neon-purple) with custom providers (custom-openai, custom-anthropic), Keychain credential storage, and provider configuration that persists across restarts. CI 8/8 green on this commit.

SHA-256: `6bb85438fd4471c882877f98ea5f1a5437c9d1cd41b28026e30079d60197c508`

Sideload with your own signing (AltStore, TrollStore, or Xcode). The bundle id is `app.jackfruit686.openmind-harness`.

## What lives here

- `app/` — the iOS app (WKWebView + guest launcher + host bridge)
- `ish-arm64/` — the vendored iSH-ARM64 emulator
- `rootfs/` — the guest overlay (launcher, self-test) staged into the image
- `scripts/build-rootfs.sh` — builds the guest image: Alpine 3.21 + OpenCode 1.19.6
- `Makefile` — `emulator`, `rootfs`, `project`, `app`, `install`, `run`, `test`, `archive`
- `.github/workflows/build-ipa.yml` — builds the unsigned IPA on a macOS runner

## The harness comes from its own repo

This repo is the iOS app **only**. The harness itself — `opencode.json`, skills, plugins, scripts, commands — lives in [tjcrims0nx/openmind-harness](https://github.com/tjcrims0nx/openmind-harness) and is the single source of truth. The build fetches it:

- **CI:** the workflow checks the harness repo out into `harness/` before building the rootfs.
- **Local:** `scripts/build-rootfs.sh` clones it into `harness/` when it is missing (shallow, `main`). Point `HARNESS_DIR` at a local harness checkout to use that instead, or `HARNESS_REF` for a different ref.

So a fresh clone of this repo builds straight away — it just needs git and network for the one harness fetch.

## Current iOS + iPadOS port (November 27, 2026)

**Native iOS and iPadOS UI:** Both iPhone and iPad now open the same OMH-branded native SwiftUI dashboard. iPad uses the larger workspace layout; iPhone adapts to the compact width. The dashboard is black/neon-purple with the ambient wave, provider selector, conversation history, and a floating composer. The OpenCode editor remains a native navigation destination on both devices. GitHub CI runs independent **iPadOS** and **iOS iPhone** simulator UI smoke jobs; results must pass separately before the app's native UI is considered verified.

The iOS/iPadOS rootfs now packages the harness at verified commit `55f62a9`, including the updated dashboard, agent/workflow/task runtime, built-in MCP bridge, opt-in live HTTPS connector and official Vercel OAuth MCP registration helper. The effective guest OpenCode config contains `google/gemini-3.5-flash-lite` and preserves the local OMH MCP registration. User-authorized changes to the persistent config remain visible to OpenCode.

**Linux sandbox:** `bubblewrap` is installed in Alpine. The guest command `omh-sandbox-check` reports whether an actual namespace/mount probe succeeds. iSH is a Linux emulator on iPadOS and may block these kernel features. In that case sandbox tasks refuse execution; installing Bubblewrap must not be mistaken for verified isolation.

**Live/MCP commands in the iPad Terminal:** `omh-runtime status`, `omh-runtime doctor`, `omh-vercel-mcp --dry-run`, `omh-vercel-mcp`, and `omh-live` (requires a strong `OMH_LIVE_TOKEN`; binds loopback only). The hosted Vercel dashboard additionally requires an authenticated HTTPS transport; no inbound remote access is enabled automatically.

**Branding:** The official cobalt cyberpunk hexagon-M image lives in `branding/omh-hexagon.webp` and is converted into the native Xcode app icon and brand mark by `scripts/sync-omh-branding.sh`. The guest dashboard uses the same original artwork.

**Verification:** the GitHub workflow builds the guest rootfs, runs a host-side loopback API probe, compiles an unsigned device IPA using Xcode, then runs an iPad simulator launch/UI test. A successful IPA build does not imply the emulator launched: the separate simulator job must also pass. The build explicitly checks the bundled MCP scripts, sandbox diagnostic, OpenCode model and guest dashboard readiness.

## Build

```sh
make emulator   # build the iSH-ARM64 CLI
make rootfs     # build build/root.tar.gz (Alpine + OpenCode + harness config)
bash scripts/sync-omh-branding.sh  # (macOS) derive Xcode icons from official OMH artwork
make project    # (re)generate OMH.xcodeproj
make app        # unsigned device build (OMH.app)
```

CI builds the unsigned IPA on every manual run (`Build unsigned IPA` workflow) and uploads it as an artifact. Install it on your iPad with your own signing — the bundle id is `app.jackfruit686.openmind-harness`.

## iPad workspace

iPad opens the OpenMind Harness dashboard. Its three-column desktop layout, app icon, search, feature views, runtime inspector and activity panels come directly from the harness repository. The app serves them over loopback inside the Linux guest, using the same workspace state as the runtime CLI and the OpenCode MCP bridge. The dashboard adapts to portrait and narrower window sizes. From the guest terminal, run `omh-runtime status` or `omh-runtime task:list` to inspect the same workspace.

Tap **OpenCode** to open the editor. Tap **Dashboard** in the navigation bar to return. Both views keep their in-memory session while switching. The editor starts on demand. On iPhone the editor opens directly.

In the editor, at 740 points of usable window width, iPad shows a persistent sidebar for Workspace, Terminal, Activity, Server Log and Capabilities. At 1040 points, inspectors open beside the live OpenCode session. Choose Workspace or Done to close an inspector. Narrow windows use the compact toolbar. Resizing and rotating keep the current web session mounted.

## Test it on your iPad

First launch imports the guest image (the initial import can take longer on some devices). Work through these in order; what success looks like is in
brackets.

1. **Install** — sign the IPA with your Apple ID and sideload it. Open the
   app. [The app opens; a progress overlay shows the guest starting.]
2. **First boot** — wait for the overlay to clear and the OpenMind dashboard
   to appear. [Dashboard state connects and Refresh responds. The OpenCode editor is available through its own navigation button.]
3. **Sign in with ChatGPT Plus** — open the Terminal (`>_` in the control
   bar) and run `opencode auth login --provider openai --method "ChatGPT Pro/Plus (headless)"`.
   Enter the shown code at `auth.openai.com/codex/device` in Safari.
   [The terminal reports the login succeeded; no key was typed anywhere.]
4. **First prompt** — in the web UI, type `Say only the word ok.` and send.
   [The selected and authenticated provider answers `ok`. Check model selection and credentials; a ChatGPT subscription does not automatically provide API credits.]
5. **Switch provider mid-session** — open the model picker (top of the UI),
   switch to `experientiallabs/deepseek-v4.1-flash:free`, and ask a
   follow-up in the same session. [The free fallback answers and the
   earlier GPT-5 exchange is still in the session — memory intact.]
6. **Switch model back** — pick `openai/gpt-5` again in the same session
   and ask another question. [GPT-5 answers; the session still holds the
   whole conversation.]
7. **Plan mode** — switch the agent to `plan` and ask it to plan a small
   change before editing. [It explores and writes a plan without editing
   files.]
8. **Sub-agent** — ask the primary agent to use the reviewer subagent on
   your current changes. [A read-only review comes back; nothing is edited.]
9. **Sessions** — leave the app, reopen it, and check the session list.
   [Your session is still there and resumes.]
10. **Rotate the iPad** — turn it to landscape and back, including upside
    down. [The layout follows all four orientations.]

If a step fails, note the exact step and what you saw (a screenshot of the
overlay or the Terminal output helps); the app's Log screen (`≡` menu)
holds the guest and server logs.

## Physical iPad verification (beta.2, November 25, 2026)

Beta.2 was installed over beta.1 on a physical iPad (no data loss) and verified working:

- **Startup** — the launch gate starts the coding runtime and the dashboard API together; both report ready (harness runtime on port 3080, dashboard API on port 4177).
- **Guest terminal** — the iSH Alpine guest shell is reachable and usable.
- **Native chat** — the OpenUI chat view opens with the provider selector and composer.

![Startup diagnostics — both services ready](docs/images/beta2-startup.jpg)

![Guest terminal — Alpine shell](docs/images/beta2-terminal.jpg)

![Native chat — OpenUI](docs/images/beta2-chat.jpg)

The release stays a beta until reopening works reliably across repeated force-close and relaunch cycles on a physical iPad; simulator success alone is not sufficient.

## Split history

Split out of [tjcrims0nx/openmind-harness](https://github.com/tjcrims0nx/openmind-harness) on 2026-11-21: the iOS app moved here, the harness stayed there. The harness repo's Linux (`linux-setup.sh`) and Termux (`termux-setup.sh`) setups are unchanged.

## Provider connectors (not app sign-in)

The iOS app bundles the canonical OpenMind Harness `opencode.json` from the harness repository. The connector provider list includes OpenAI / ChatGPT models (`OPENAI_API_KEY`), Anthropic / Claude (`ANTHROPIC_API_KEY`), Google Gemini (`GEMINI_API_KEY`), DeepSeek (`DEEPSEEK_API_KEY`), GLM/Z.AI (`ZAI_API_KEY`), Kimi/Moonshot (`MOONSHOT_API_KEY`), and Qwen/DashScope (`DASHSCOPE_API_KEY`). The universal OpenAI-compatible endpoint remains available using `OPENMIND_CUSTOM_BASE_URL` and `OPENMIND_CUSTOM_API_KEY`. These are model-provider credentials, **not** credentials for entering the iOS app.

The provider settings support API keys. OpenCode may also offer its own supported interactive provider authorization (including ChatGPT account authorization where available); a ChatGPT subscription is not an OpenAI API key, and Claude subscription credentials are not interchangeable with Anthropic API keys. No custom account OAuth login is implemented by this app — the Official Account Login option in the Provider Connections menu hands off to OpenCode's own `opencode auth login` command in the guest terminal. Provider credentials should be configured through the runtime's protected auth/configuration mechanisms, not embedded in source, committed to Git, or placed in URL query strings. A fresh iOS build must fetch the updated harness revision to include these connectors.

**Provider verification implementation:** There are two verification paths. The iOS app has a native one: the Provider Connections menu (Menu → Provider Connections) lets you save an API key to the device Keychain, and "Verify Saved Key" probes the provider's official list-models endpoint directly from the app — no dashboard administrator token needed. The harness dashboard also offers a Connector Settings status/Verify panel backed by administrator-authorized API probes; that panel requires configured credentials and a local dashboard administrator token. The iOS guest imports the dashboard from the harness source at build time. Rebuild the iOS guest image from the updated harness revision before testing on device.
