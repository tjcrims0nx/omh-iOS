import SwiftUI
import UIKit
import Security
import WebKit
import OMHMCP
import OSLog

@main
struct OpenMindApp: App {
    var body: some Scene { WindowGroup { Workspace() } }
}

enum Keys {
    private static let log = Logger(subsystem: "app.jackfruit686.openmind-harness.clean", category: "Keychain")
    static let service = "app.jackfruit686.openmind-harness.clean"
    static func save(_ token: String, account: String) -> Bool {
        let key: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: service, kSecAttrAccount as String: account]
        let data = Data(token.utf8)
        let update = SecItemUpdate(key as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        if update != errSecItemNotFound {
            log.error("Keychain update failed with status \(update, privacy: .public)")
            return false
        }
        var insert = key
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(insert as CFDictionary, nil)
        if status != errSecSuccess { log.error("Keychain add failed with status \(status, privacy: .public)") }
        return status == errSecSuccess
    }

    static func remove(_ account: String) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: account]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static func get(_ account: String) -> String? {
        let key: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var value: CFTypeRef?
        guard SecItemCopyMatching(key as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

private struct Runtime: Equatable {
    let url: URL
    let token: String
    var port: Int { url.port ?? 443 }
    func accepts(_ target: URL?) -> Bool {
        guard let target else { return false }
        return target.scheme == "https" && target.host?.lowercased() == url.host?.lowercased()
            && (target.port ?? 443) == port && target.user == nil && target.password == nil
    }
    static func endpoint(_ text: String) -> URL? {
        guard let u = URL(string: text), isValidEndpoint(u),
              u.query == nil, u.fragment == nil, u.path.isEmpty || u.path == "/" else { return nil }
        return u
    }
}

private struct Workspace: View {
    private enum RuntimeField: Hashable { case address }
    private enum LoadPhase: Equatable {
        case opening, ready, failed(String)
    }
    @FocusState private var runtimeField: RuntimeField?
    @AppStorage("runtimeAddress") private var address = ""
    @State private var runtime: Runtime?
    @State private var pendingRuntime: Runtime?
    @State private var presentation = false
    @State private var setupInWorkspace = false
    @State private var entry = ""
    @State private var token = ""
    @State private var issue: String?
    @State private var loadPhase = LoadPhase.opening
    @State private var bridgeShowing = false
    @State private var personalModelShowing = false
    @State private var personalModelRevision = UUID()
    @State private var revision = UUID()

    var body: some View {
        NavigationStack {
            Group {
                if setupInWorkspace {
                    connectionForm
                } else if let runtime {
                    let current = revision
                    Dashboard(runtime: runtime, personalModelRevision: personalModelRevision,
                              workspaceExposed: loadPhase == .ready, ready: {
                        if revision == current, loadPhase == .opening { loadPhase = .ready }
                    }, issue: {
                        if revision == current { loadPhase = .failed($0) }
                    }).id(current)
                        .accessibilityHidden(loadPhase != .ready)
                        .overlay {
                            switch loadPhase {
                            case .opening:
                                startupPanel(connecting: true)
                                    .onAppear {
                                        if UIAccessibility.isVoiceOverRunning {
                                            UIAccessibility.post(notification: .announcement, argument: openingStatus)
                                        }
                                    }
                            case .failed(let detail):
                                startupPanel(connecting: false, failure: detail)
                            case .ready:
                                EmptyView()
                            }
                        }
                } else {
                    startupPanel(connecting: false)
                }
            }
            .navigationTitle(setupInWorkspace ? "Runtime connection" : "OpenMind")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button("Model") { personalModelShowing = true }.accessibilityLabel("Custom model provider")
                    Button("Bridge") { bridgeShowing = true }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    if setupInWorkspace { Button("Cancel") { closeSetup() } }
                    else if runtime != nil { Button("Connection") { configure() } }
                }
            }
            .sheet(isPresented: $bridgeShowing) { BridgeView() }
            .sheet(isPresented: $personalModelShowing) {
                PersonalProviderSettings { personalModelRevision = UUID() }
            }
            .sheet(isPresented: $presentation, onDismiss: finishConnection) {
                NavigationStack {
                    connectionForm.navigationTitle("Runtime connection")
                }.onDisappear { token = "" }
            }
            .onAppear {
                if runtime == nil, let url = Runtime.endpoint(address),
                   let token = Keys.get("runtime:" + url.absoluteString) {
                    runtime = Runtime(url: url, token: token)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func finishConnection() {
        guard let pendingRuntime else { return }
        self.pendingRuntime = nil
        // Mount the new web view only after the native form is dismissed.
        loadPhase = .opening
        runtime = pendingRuntime
        revision = UUID()
    }
    private let openingStatus = "Opening the trusted HTTPS workspace…"

    private func startupPanel(connecting: Bool, failure: String? = nil) -> some View {
        let surface = Color(red: 25.0 / 255, green: 20.0 / 255, blue: 33.0 / 255)
        let base = Color(red: 16.0 / 255, green: 13.0 / 255, blue: 23.0 / 255)
        let accent = Color(red: 213.0 / 255, green: 164.0 / 255, blue: 1)
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "terminal").foregroundStyle(accent).accessibilityHidden(true)
                Text("OpenMind Harness").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if connecting { ProgressView().tint(accent).accessibilityHidden(true) }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("> workspace").foregroundStyle(accent).accessibilityHidden(true)
                Text(failure != nil ? "Runtime unavailable" : connecting ? openingStatus : "Waiting for a trusted runtime connection.")
                    .accessibilityIdentifier("workspace-startup-status")
                if let failure { Text(failure).accessibilityIdentifier("workspace-startup-error") }
            }
            .font(.callout.monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(base, in: RoundedRectangle(cornerRadius: 8))
            if failure != nil {
                HStack {
                    Button("Retry") { loadPhase = .opening; revision = UUID() }
                        .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(base)
                    Button("Edit connection") { configure() }.tint(accent)
                }
            } else if !connecting {
                Button("Connect runtime") { configure() }
                    .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(base)
            }
        }
        .padding(18)
        .frame(maxWidth: 420, alignment: .leading)
        .background(surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(accent.opacity(0.22), lineWidth: 1) }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(base.ignoresSafeArea())
    }
    private var connectionForm: some View {
        Form {
            TextField("https://runtime.example", text: $entry)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .textContentType(.URL)
                .focused($runtimeField, equals: .address)
                .submitLabel(.done).onSubmit { runtimeField = nil }
            // A runtime URL and access token are not a Passwords login form.
            // Use the same masked UIKit input on both device families.
            RuntimeTokenField(token: $token)
            if let issue { Text(issue).foregroundStyle(.red).accessibilityIdentifier("runtime-connect-error") }
            Button("Connect") { connect() }.accessibilityIdentifier("runtime-connect-submit")
            if runtime != nil { Button("Disconnect", role: .destructive) {
                address = ""; loadPhase = .opening; runtime = nil; revision = UUID(); presentation = false
            } }
        }
    }
    private func configure() {
        entry = address; token = ""; issue = nil
        if runtime == nil { setupInWorkspace = true }
        else { presentation = true }
    }
    private func closeSetup() {
        runtimeField = nil
        token = ""
        issue = nil
        setupInWorkspace = false
    }
    private func connect() {
        guard let url = Runtime.endpoint(entry.trimmingCharacters(in: .whitespacesAndNewlines)),
              token.range(of: #"^[A-Za-z0-9_-]{32,128}$"#, options: .regularExpression) != nil else {
            issue = "Enter a root HTTPS address and its runtime token."; return
        }
        guard Keys.save(token, account: "runtime:" + url.absoluteString) else {
            issue = "Could not save the token in Keychain."; return
        }
        runtimeField = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        address = url.absoluteString
        pendingRuntime = Runtime(url: url, token: token)
        if setupInWorkspace {
            closeSetup()
            finishConnection()
        } else {
            presentation = false
        }
    }
}

// Enter the token in UIKit so Done resigns the actual secure
// input before SwiftUI replaces the setup form with the workspace.
private struct RuntimeTokenField: UIViewRepresentable {
    @Binding var token: String

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = "Runtime access token"
        field.accessibilityLabel = "Runtime access token"
        field.isSecureTextEntry = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.keyboardType = .asciiCapable
        field.returnKeyType = .done
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.token = $token
        if field.text != token { field.text = token }
    }

    static func dismantleUIView(_ field: UITextField, coordinator: Coordinator) {
        field.resignFirstResponder()
        field.delegate = nil
        field.text = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(token: $token) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var token: Binding<String>
        init(token: Binding<String>) { self.token = token }

        @objc func textChanged(_ sender: UITextField) { token.wrappedValue = sender.text ?? "" }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return false
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
private final class FixtureTouchWebView: WKWebView {
    private let touchLog = Logger(subsystem: "app.jackfruit686.openmind-harness.clean", category: "TouchProbe")

    private var scheduledWindowSamples = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Observe app-owned native hit paths without intercepting or injecting input.
        guard window != nil, !scheduledWindowSamples,
              UIDevice.current.userInterfaceIdiom == .phone else { return }
        scheduledWindowSamples = true
        for delay in [3.0, 6.0, 10.0, 15.0, 21.0, 28.0, 37.0, 48.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.sampleAttachmentWindow()
            }
        }
    }

    private func sampleAttachmentWindow() {
        guard window != nil else { return }
        evaluateJavaScript("""
            (() => {
                const rect = document.querySelector('button[aria-label="Add photos or files"]')?.getBoundingClientRect();
                return rect && rect.width > 0 && rect.height > 0
                    ? [rect.x + rect.width / 2, rect.y + rect.height / 2] : null;
            })()
            """) { [weak self] value, _ in
            guard let self, let values = value as? [NSNumber], values.count == 2,
                  let host = self.window, let scene = host.windowScene else { return }
            let point = CGPoint(x: values[0].doubleValue, y: values[1].doubleValue)
            guard self.bounds.contains(point) else { return }
            let location = host.convert(point, from: self)
            let windows = scene.windows.filter { !$0.isHidden && $0.alpha > 0.01 }
            let paths = windows.map { candidate in
                let position = candidate.convert(location, from: host)
                var target = candidate.hitTest(position, with: nil)
                let reachesWeb = target?.isDescendant(of: self) == true || target === self
                var names: [String] = []
                while let view = target, names.count < 5 {
                    names.append(String(describing: type(of: view)))
                    target = view.superview
                }
                let windowName = String(describing: type(of: candidate))
                let path = names.joined(separator: "/")
                return "\(windowName) key=\(candidate.isKeyWindow) web=\(reachesWeb) hit=\(path)"
            }.joined(separator: " | ")
            self.touchLog.notice("UIKit window sample x=\(Int(location.x), privacy: .public) y=\(Int(location.y), privacy: .public) \(paths, privacy: .public)")
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let target = super.hitTest(point, with: event)
        // The synthetic fixture logs only actual UIKit hit testing, never content.
        if event?.type == .touches, bounds.contains(point) {
            let view = target.map { String(describing: type(of: $0)) } ?? "none"
            touchLog.notice("UIKit touch x=\(Int(point.x), privacy: .public) y=\(Int(point.y), privacy: .public) target=\(view, privacy: .public)")
        }
        return target
    }
}
#endif

private struct Dashboard: UIViewRepresentable {
    let runtime: Runtime
    let personalModelRevision: UUID
    let workspaceExposed: Bool
    let ready: () -> Void
    let issue: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(runtime, personalModelRevision, ready, issue) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.userContentController.addScriptMessageHandler(context.coordinator.personalProvider,
                                                                    contentWorld: .page, name: "omhPersonalProvider")
        #if DEBUG && targetEnvironment(simulator)
        let inspectFixture = ["https://[::1]:4443", "https://[::1]:4446"].contains(runtime.url.absoluteString)
            && ProcessInfo.processInfo.arguments.contains("-OMHInspectSimulatorComposer")
        // Report only fixture categories, never the textarea's text.
        if inspectFixture {
            let script = WKUserScript(source: """
                const marker = document.createElement('span');
                marker.style.cssText = 'position:fixed;left:1px;top:1px;pointer-events:none;font-size:1px';
                document.body.appendChild(marker);
                let clicks = 0, pointerUps = 0, fileClicks = 0, fileUps = 0, fileDowns = 0;
                let fileTarget = 'none', lastDocumentEvent = 'none';
                const buttonSelector = 'button[aria-label="Add photos or files"]';
                let pending = null;
                const update = () => {
                    pending = null;
                    const input = document.getElementById('message');
                    const status = !input ? 'missing' : !input.value ? 'empty' :
                        input.value === 'Plan a project' ? 'matches' : 'other';
                    const button = document.querySelector(buttonSelector);
                    const rect = button?.getBoundingClientRect();
                    const center = rect && document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2);
                    const centerHit = center?.closest(buttonSelector) ? 'button' : center?.tagName || 'none';
                    const panel = document.getElementById('omh-ios-file-menu');
                    const next = 'Simulator draft: ' + status + '; clicks: ' + clicks + '; pointer releases: ' + pointerUps +
                        '; attachment click/up/down: ' + [fileClicks,fileUps,fileDowns].join('/') +
                        '; target: ' + fileTarget + '; document event: ' + lastDocumentEvent + '; center hit: ' + centerHit +
                        '; expanded: ' + (button?.getAttribute('aria-expanded') ?? 'missing') +
                        '; disabled: ' + Boolean(button?.disabled) + '; menu: ' + Boolean(panel?.getClientRects().length);
                    if (marker.textContent !== next) marker.textContent = next;
                };
                // Steady pages should not rewrite accessibility nodes during XCTest snapshots.
                const schedule = () => { if (pending === null) pending = requestAnimationFrame(update); };
                for (const type of ['click', 'pointerup', 'pointerdown']) {
                    document.addEventListener(type, event => {
                        lastDocumentEvent = type + ':' + (event.target.closest?.(buttonSelector) ? 'attachment' : event.target.tagName || 'unknown');
                        if (event.target.closest?.('[aria-label="Prompt suggestions"] button')) {
                            if (type === 'click') clicks++; else if (type === 'pointerup') pointerUps++;
                        }
                        if (event.target.closest?.(buttonSelector)) {
                            if (type === 'click') fileClicks++;
                            if (type === 'pointerup') fileUps++;
                            if (type === 'pointerdown') fileDowns++;
                            fileTarget = event.pointerType || 'click';
                        }
                        schedule();
                    }, true);
                }
                const observer = new MutationObserver(changes => {
                    if (changes.some(change => !marker.contains(change.target))) schedule();
                });
                observer.observe(document.body, {subtree: true, childList: true, attributes: true,
                    attributeFilter: ['disabled', 'aria-expanded']});
                document.addEventListener('input', schedule, true);
                window.visualViewport?.addEventListener('resize', schedule);
                document.addEventListener('scroll', schedule, {capture: true, passive: true});
                window.addEventListener('pagehide', () => {
                    observer.disconnect();
                    if (pending !== null) cancelAnimationFrame(pending);
                }, {once: true});
                schedule();
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
            configuration.userContentController.addUserScript(script)
            let arguments = ProcessInfo.processInfo.arguments
            if runtime.url.absoluteString == "https://[::1]:4443",
               let flag = arguments.firstIndex(of: "-OMHInspectVisualParity"),
               let raw = arguments.dropFirst(flag + 1).first,
               let session = UUID(uuidString: raw) {
                // DEBUG-only, for the exact synthetic HTTPS fixture. Keep visual
                // observations out of WebKit AX and never read or send chat/keys.
                let visualProbe = WKUserScript(source: #"""
                    (() => {
                        const endpoint = '/__omh_visual/\#(session.uuidString.lowercased())/report';
                        let lastReport = '', sequence = 0;
                        const publish = (state, layout) => {
                            const ui = layout ? JSON.stringify(layout) : '';
                            const combined = state + ui;
                            if (combined === lastReport) return;
                            lastReport = combined;
                            const seq = ++sequence;
                            const url = endpoint + '?seq=' + seq + '&state=' + encodeURIComponent(state) + '&ui=' + encodeURIComponent(ui);
                            const transmit = attempt => {
                                const retry = () => {
                                    if (attempt < 3 && seq === sequence) setTimeout(() => transmit(attempt + 1), 150);
                                };
                                fetch(url, {cache:'no-store', credentials:'same-origin'})
                                    .then(result => { if (!result.ok) retry(); }, retry);
                            };
                            transmit(1);
                        };
                        const motion = matchMedia('(prefers-reduced-motion: reduce)');
                        let chipsSeen = false, thinkingSeen = false, frame = null, resample = null;
                        let samples = new WeakMap();
                        const samplingSurface = document.createElement('canvas');
                        samplingSurface.width = samplingSurface.height = 16;
                        const pixels = samplingSurface.getContext('2d', {willReadFrequently: true});

                        const drawn = (element) => {
                            if (!element) return false;
                            const rect = element.getBoundingClientRect();
                            const viewport = visualViewport;
                            const left = viewport?.offsetLeft ?? 0;
                            const top = viewport?.offsetTop ?? 0;
                            const right = left + (viewport?.width ?? innerWidth);
                            const bottom = top + (viewport?.height ?? innerHeight);
                            if (!(rect.width > 0 && rect.height > 0 && rect.right > left && rect.left < right &&
                                  rect.bottom > top && rect.top < bottom)) return false;
                            for (let current = element; current; current = current.parentElement) {
                                const style = getComputedStyle(current);
                                if (style.display === 'none' || style.visibility !== 'visible' || Number(style.opacity) === 0) return false;
                                if (current !== element && /hidden|clip|auto|scroll/.test(style.overflowY + style.overflowX)) {
                                    const clip = current.getBoundingClientRect();
                                    if (rect.right <= clip.left || rect.left >= clip.right ||
                                        rect.bottom <= clip.top || rect.top >= clip.bottom) return false;
                                }
                            }
                            return true;
                        };
                        const hasColor = (css, rgb) => css.replaceAll(' ', '').includes(rgb);
                        const moving = (key, type, value) => {
                            const previous = samples.get(key);
                            if (previous?.type === type && (previous.moved || previous.value !== value)) {
                                samples.set(key, {type, value, moved: true});
                                return 'animated';
                            }
                            samples.set(key, {type, value, moved: false});
                            return 'sampling';
                        };
                        const orb = (root, artColor, duration, layer) => {
                            if (!drawn(root)) return 'hidden';
                            if (root.dataset.renderer === 'webgpu') {
                                const canvas = root.querySelector('canvas');
                                if (motion.matches || !drawn(canvas) || !pixels) return 'incorrect';
                                try {
                                    pixels.clearRect(0, 0, 16, 16);
                                    pixels.drawImage(canvas, 0, 0, 16, 16);
                                    const rgba = pixels.getImageData(0, 0, 16, 16).data;
                                    if (!rgba.some((value, index) => index % 4 === 3 && value > 0)) return 'sampling';
                                    return moving(root, 'gpu', rgba.join(','));
                                } catch {
                                    return 'sampling';
                                }
                            }
                            const art = root.querySelector('.composer-orb-fallback');
                            if (!drawn(art)) return 'hidden';
                            const gradient = getComputedStyle(art).backgroundImage;
                            if (!gradient.includes('conic-gradient(') || !hasColor(gradient, artColor)) return 'incorrect';
                            const style = getComputedStyle(art, layer);
                            if (layer && (style.content === 'none' || style.content === 'normal' ||
                                style.visibility !== 'visible' || Number(style.opacity) === 0 ||
                                !style.backgroundImage.includes('conic-gradient('))) return 'incorrect';
                            if (motion.matches) return style.animationName === 'none' ? 'static' : 'incorrect';
                            if (style.animationName !== 'composer-orb-tide' || style.animationDuration !== duration ||
                                style.animationPlayState !== 'running') return 'incorrect';
                            return moving(art, layer ?? 'base', style.transform);
                        };
                        // Read only these known controls and categorical results; never
                        // return arbitrary DOM text, input values or any credentials.
                        const label = element => (element?.getAttribute('aria-label') ?? element?.textContent ?? '').trim();
                        const layout = (shell, composer) => {
                            const input = composer?.querySelector('textarea#message');
                            const send = composer?.querySelector('button[type="submit"]');
                            const select = shell?.querySelector('select#chat-provider');
                            const viewport = visualViewport;
                            const width = Math.round(viewport?.width ?? innerWidth);
                            const left = viewport?.offsetLeft ?? 0, top = viewport?.offsetTop ?? 0;
                            const point = element => {
                                if (!drawn(element) || element.disabled) return null;
                                const r = element.getBoundingClientRect();
                                const x = r.left + r.width / 2, y = r.top + r.height / 2;
                                const target = document.elementFromPoint(x, y);
                                if (!element.contains(target) || x < left || x >= left + width ||
                                    y < top || y >= top + (viewport?.height ?? innerHeight)) return null;
                                return [Math.round(x - left), Math.round(y - top)];
                            };
                            const buttons = [...document.querySelectorAll('button, [role="button"]')];
                            const heading = shell?.querySelector('.empty-state h2');
                            return {
                                width, model: point(select), composer: point(input), send: point(send),
                                shell: drawn(shell) && shell.classList.contains('native-design'),
                                heading: drawn(heading) && label(heading) === 'What can I help you build?',
                                composerNamed: drawn(input) && label(input) === 'Message composer',
                                sendNamed: drawn(send) && label(send).startsWith('Send'),
                                legacyConnect: buttons.some(b => label(b) === 'Connect'),
                                legacyOpenCode: buttons.some(b => label(b) === 'OpenCode'),
                                providerListed: Array.from(select?.options ?? []).some(o => o.value === 'ios-personal' && !o.disabled),
                                providerSelected: select?.value === 'ios-personal',
                                composerFocused: Boolean(input && document.activeElement === input),
                                draftExact: input?.value === 'Verify the custom API',
                                replyExact: [...document.querySelectorAll('article.message.assistant .message-body')].some(body =>
                                    drawn(body) && body.innerText.trim() === 'Custom HTTPS model replied.'),
                            };
                        };
                        const correct = state => state === (motion.matches ? 'static' : 'animated');
                        const measure = () => {
                            frame = null;
                            const shell = document.querySelector('.omh-shell');
                            const stage = shell?.querySelector('.stage');
                            const composer = shell?.querySelector('.composer');
                            const stageStyled = stage && hasColor(getComputedStyle(stage).backgroundColor, '16,13,23') &&
                                hasColor(getComputedStyle(stage, '::before').backgroundImage, '48,32,71') &&
                                hasColor(getComputedStyle(stage, '::after').backgroundImage, '68,36,91');
                            const composerStyled = composer &&
                                hasColor(getComputedStyle(composer).backgroundImage, '27,24,36');
                            const palette = stageStyled && composerStyled && hasColor(getComputedStyle(shell).color, '243,239,248');
                            const chips = [...document.querySelectorAll('[aria-label="Prompt suggestions"] button')];
                            chipsSeen ||= chips.length === 3 && chips.every(button => {
                                const icon = button.querySelector('svg.suggestion-arrow[aria-hidden="true"]');
                                return drawn(icon) && button.getBoundingClientRect().height >= 44 &&
                                    icon.querySelector('path')?.getAttribute('d') === 'M3 9 9 3M4 3h5v5';
                            });
                            const silver = orb(composer?.querySelector('.liquid-compose-input .orb-black'), '106,116,132', '3.8s', '::after');
                            const thinking = orb(shell?.querySelector('.assistant-waiting .orb-purple[data-active="true"]'),
                                '203,115,255', '1.9s', '::after');
                            const reply = orb(shell?.querySelector('.message.assistant .orb-purple[data-drifting="true"]'),
                                '203,115,255', '5.2s', null);
                            thinkingSeen ||= correct(thinking);
                            const state = 'Visual parity: palette=' + (palette ? 'desktop' : 'incorrect') +
                                '; chips=' + (chipsSeen ? 'desktop' : 'missing') +
                                '; motion=' + (motion.matches ? 'reduced' : 'full') +
                                '; silver=' + silver + '; thinking=' + thinking +
                                '; observed-thinking=' + thinkingSeen + '; reply=' + reply;
                            publish(state, \#(UIDevice.current.userInterfaceIdiom == .pad ? "true" : "false")
                                ? layout(shell, composer) : null);
                            if ([silver, thinking, reply].includes('sampling') && resample === null) {
                                resample = setTimeout(() => { resample = null; schedule(); }, 80);
                            }
                        };
                        const schedule = () => { if (frame === null) frame = requestAnimationFrame(measure); };
                        const observer = new MutationObserver(schedule);
                        observer.observe(document.body, {subtree: true, childList: true, characterData: true, attributes: true,
                            attributeFilter: ['class', 'data-active', 'data-drifting', 'data-renderer', 'style', 'disabled', 'aria-label']});
                        for (const name of ['input', 'change', 'focusin', 'focusout']) {
                            document.addEventListener(name, schedule, true);
                        }
                        motion.addEventListener('change', () => {
                            thinkingSeen = false;
                            samples = new WeakMap();
                            schedule();
                        });
                        // A new message enters at zero opacity; style changes do not emit DOM mutations.
                        const afterMessageEntrance = event => {
                            if (event.animationName === 'omh-message-in') schedule();
                        };
                        document.addEventListener('animationend', afterMessageEntrance);
                        document.addEventListener('animationcancel', afterMessageEntrance);
                        visualViewport?.addEventListener('resize', schedule);
                        document.addEventListener('scroll', schedule, {capture: true, passive: true});
                        window.addEventListener('pagehide', () => {
                            observer.disconnect();
                            clearTimeout(resample);
                            cancelAnimationFrame(frame);
                        }, {once: true});
                        schedule();
                    })();
                    """#, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
                configuration.userContentController.addUserScript(visualProbe)
            }
        }
        #endif
        let web: WKWebView
        #if DEBUG && targetEnvironment(simulator)
        if inspectFixture {
            web = FixtureTouchWebView(frame: .zero, configuration: configuration)
        } else {
            web = WKWebView(frame: .zero, configuration: configuration)
        }
        #else
        web = WKWebView(frame: .zero, configuration: configuration)
        #endif
        applyWorkspaceExposure(to: web)
        web.navigationDelegate = context.coordinator
        context.coordinator.open(web)
        return web
    }
    private func applyWorkspaceExposure(to web: WKWebView) {
        // WebKit can publish a remote AX subtree before SwiftUI removes
        // the sibling opening panel. Gate UIKit itself without hiding the
        // WebView from rendering, which would impede the two-frame probe.
        if web.accessibilityElementsHidden == workspaceExposed {
            web.accessibilityElementsHidden = !workspaceExposed
        }
        if web.isUserInteractionEnabled != workspaceExposed {
            web.isUserInteractionEnabled = workspaceExposed
        }
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        applyWorkspaceExposure(to: uiView)
        guard context.coordinator.personalModelRevision != personalModelRevision else { return }
        context.coordinator.personalModelRevision = personalModelRevision
        context.coordinator.personalProvider.cancelPending()
        uiView.evaluateJavaScript("window.dispatchEvent(new Event('omh-ios-provider-change'))")
    }
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "omhPersonalProvider", contentWorld: .page)
        web.navigationDelegate = nil
        web.stopLoading()
    }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let runtime: Runtime
        let issue: (String) -> Void
        let ready: () -> Void
        let personalProvider: PersonalProviderBridge
        var personalModelRevision: UUID
        private var initialNavigation: WKNavigation?
        private var watchdog: Task<Void, Never>?
        private var opening = true
        private var stopped = false

        init(_ runtime: Runtime, _ revision: UUID, _ ready: @escaping () -> Void, _ issue: @escaping (String) -> Void) {
            self.runtime = runtime
            self.issue = issue
            self.ready = ready
            self.personalModelRevision = revision
            self.personalProvider = PersonalProviderBridge(trustedOrigin: runtime.accepts)
        }
        func open(_ view: WKWebView) {
            initialNavigation = view.load(URLRequest(url: runtime.url, cachePolicy: .reloadIgnoringLocalCacheData))
            // A new private WebKit session can cold-start both child processes
            // before beginning TLS. Give the document its own finite budget.
            armOpeningWatchdog(45_000_000_000,
                               failure: "The trusted HTTPS workspace document did not finish loading in time.",
                               in: view)
        }

        private func armOpeningWatchdog(_ nanoseconds: UInt64, failure: String, in view: WKWebView) {
            watchdog?.cancel()
            watchdog = Task { @MainActor [weak self, weak view] in
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled, let self, self.opening else { return }
                self.fail(failure)
                view?.stopLoading()
            }
        }

        func stop() {
            guard !stopped else { return }
            stopped = true
            clearOpening()
            personalProvider.stop()
        }

        private func clearOpening() {
            opening = false
            initialNavigation = nil
            watchdog?.cancel()
            watchdog = nil
        }

        private func fail(_ detail: String) {
            guard !stopped else { return }
            stop()
            issue(detail)
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let allowed = !stopped && action.targetFrame != nil && runtime.accepts(action.request.url)
            if !allowed, opening, action.targetFrame?.isMainFrame == true {
                fail("The workspace tried to open an address outside the trusted HTTPS runtime.")
            }
            decisionHandler(allowed ? .allow : .cancel)
        }

        func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard !stopped else { decisionHandler(.cancel); return }
            guard runtime.accepts(response.response.url) else {
                if opening, response.isForMainFrame {
                    fail("The workspace responded from outside the trusted HTTPS runtime.")
                }
                decisionHandler(.cancel)
                return
            }
            if opening, response.isForMainFrame, let http = response.response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                let remedy = [401, 403].contains(http.statusCode) ? "Check the access token." : "Check the mobile OpenUI service."
                fail("The trusted runtime returned HTTP \(http.statusCode). " + remedy)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
        private func normalizedHost(_ host: String?) -> String? {
            guard let host else { return nil }
            return (host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host).lowercased()
        }
        func webView(_ view: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard !stopped else { completionHandler(.cancelAuthenticationChallenge, nil); return }
            let p = challenge.protectionSpace
            if p.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                completionHandler(.performDefaultHandling, nil); return
            }
            guard p.authenticationMethod == NSURLAuthenticationMethodHTTPBasic, !p.isProxy(),
                  p.protocol == "https", normalizedHost(p.host) == normalizedHost(runtime.url.host),
                  p.port == runtime.port, p.realm == "OpenMind Harness", challenge.previousFailureCount == 0 else {
                completionHandler(.cancelAuthenticationChallenge, nil); return
            }
            // Reuse Basic only in this WebView's private, nonpersistent store.
            // Otherwise a cold /api/state request can block for a second UI-process challenge.
            completionHandler(.useCredential, URLCredential(user: "omh", password: runtime.token, persistence: .forSession))
        }
        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            guard opening, let navigation, initialNavigation === navigation, runtime.accepts(view.url) else { return }
            let renderFailure = "The trusted runtime loaded, but OpenUI did not render. Check the mobile OpenUI build."
            // Replace, rather than extend, the document watchdog. The native
            // render deadline still runs if the WebContent timer cannot run.
            armOpeningWatchdog(15_000_000_000, failure: renderFailure, in: view)
            // A successful document load is not a mounted OpenUI app. In an
            // isolated world, give the actual visible React shell two frames
            // before revealing it. This check sends no credentials or bridge messages.
            view.callAsyncJavaScript("""
                return await new Promise(resolve => {
                    let frame = 0, visibleFrames = 0;
                    const finish = (value) => {
                        clearTimeout(timer);
                        cancelAnimationFrame(frame);
                        resolve(value);
                    };
                    const timer = setTimeout(() => finish(false), 15_000);
                    const inspect = () => {
                        const shell = document.querySelector('.omh-shell.native-design');
                        const bounds = shell?.getBoundingClientRect();
                        const visible = shell?.isConnected && bounds?.width > 0 && bounds?.height > 0
                            && getComputedStyle(shell).visibility === 'visible';
                        visibleFrames = visible ? visibleFrames + 1 : 0;
                        if (visibleFrames === 2) finish(true);
                        else frame = requestAnimationFrame(inspect);
                    };
                    frame = requestAnimationFrame(inspect);
                });
                """, arguments: [:], in: nil, in: .defaultClient) { [weak self, weak view] result in
                guard let self, let view, self.opening, self.initialNavigation === navigation,
                      self.runtime.accepts(view.url) else { return }
                if case .success(let value) = result, value as? Bool == true {
                    self.clearOpening()
                    self.ready()
                } else {
                    self.fail(renderFailure)
                }
            }
        }

        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard opening, let navigation, initialNavigation === navigation else { return }
            fail("The connection could not open. Check the HTTPS address, trusted certificate and access token.")
        }

        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard !stopped else { return }
            if opening {
                guard let navigation, initialNavigation === navigation else { return }
            } else if (error as NSError).domain == NSURLErrorDomain, (error as NSError).code == NSURLErrorCancelled {
                return
            }
            fail("The workspace stopped loading. Retry this connection.")
        }

        func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
            fail("The workspace stopped responding. Retry this connection.")
        }
    }
}
