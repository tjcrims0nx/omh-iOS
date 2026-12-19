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
    private enum RuntimeField: Hashable { case address, token }
    @FocusState private var runtimeField: RuntimeField?
    @AppStorage("runtimeAddress") private var address = ""
    @State private var runtime: Runtime?
    @State private var pendingRuntime: Runtime?
    @State private var presentation = false
    @State private var setupInWorkspace = false
    @State private var entry = ""
    @State private var token = ""
    @State private var issue: String?
    @State private var loadIssue: String?
    @State private var bridgeShowing = false
    @State private var personalModelShowing = false
    @State private var personalModelRevision = UUID()
    @State private var revision = UUID()
    @State private var workspaceReady = false

    var body: some View {
        NavigationStack {
            Group {
                if setupInWorkspace {
                    connectionForm
                } else if let runtime {
                    let current = revision
                    Dashboard(runtime: runtime, personalModelRevision: personalModelRevision, ready: {
                        if revision == current { workspaceReady = true }
                    }, issue: {
                        if revision == current { loadIssue = $0 }
                    }).id(current)
                        .overlay {
                            if !workspaceReady && loadIssue == nil {
                                startupPanel(connecting: true)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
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
            .alert("Runtime unavailable", isPresented: Binding(get: { loadIssue != nil }, set: { if !$0 { loadIssue = nil } })) {
                Button("Dismiss", role: .cancel) { loadIssue = nil }
                Button("Retry") { loadIssue = nil; workspaceReady = false; revision = UUID() }
            } message: { Text(loadIssue ?? "") }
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
        workspaceReady = false
        runtime = pendingRuntime
        revision = UUID()
    }
    private func startupPanel(connecting: Bool) -> some View {
        let surface = Color(red: 25.0 / 255, green: 20.0 / 255, blue: 33.0 / 255)
        let base = Color(red: 16.0 / 255, green: 13.0 / 255, blue: 23.0 / 255)
        let accent = Color(red: 213.0 / 255, green: 164.0 / 255, blue: 1)
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "terminal").foregroundStyle(accent)
                Text("OpenMind Harness").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if connecting { ProgressView().tint(accent).accessibilityLabel("Opening workspace") }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("> workspace").foregroundStyle(accent).accessibilityHidden(true)
                Text(connecting ? "Opening the trusted HTTPS workspace…" : "Waiting for a trusted runtime connection.")
                    .accessibilityIdentifier("workspace-startup-status")
            }
            .font(.callout.monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(base, in: RoundedRectangle(cornerRadius: 8))
            if !connecting {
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
                .textContentType(UIDevice.current.userInterfaceIdiom == .phone ? .URL : nil)
                .focused($runtimeField, equals: .address)
                .submitLabel(.done).onSubmit { runtimeField = nil }
            if UIDevice.current.userInterfaceIdiom == .phone {
                RuntimeTokenField(token: $token)
            } else {
                SecureField("Runtime access token", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($runtimeField, equals: .token)
                    .submitLabel(.done).onSubmit { runtimeField = nil }
            }
            if let issue { Text(issue).foregroundStyle(.red).accessibilityIdentifier("runtime-connect-error") }
            Button("Connect") { connect() }.accessibilityIdentifier("runtime-connect-submit")
            if runtime != nil { Button("Disconnect", role: .destructive) {
                address = ""; workspaceReady = false; runtime = nil; revision = UUID(); presentation = false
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
        if UIDevice.current.userInterfaceIdiom == .phone {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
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

// iPhone enters the token in UIKit so Done resigns the actual secure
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
        // Report only fixture categories, never the textarea's text.
        if runtime.url.absoluteString == "https://[::1]:4443",
           ProcessInfo.processInfo.arguments.contains("-OMHInspectSimulatorComposer") {
            let script = WKUserScript(source: """
                const marker = document.createElement('span');
                marker.style.cssText = 'position:fixed;left:1px;top:1px;pointer-events:none;font-size:1px';
                document.body.appendChild(marker);
                let clicks = 0, pointerUps = 0, fileClicks = 0, fileUps = 0, fileDowns = 0;
                let fileTarget = 'none', lastDocumentEvent = 'none';
                const buttonSelector = 'button[aria-label="Add photos or files"]';
                const update = () => {
                    const input = document.getElementById('message');
                    const status = !input ? 'missing' : !input.value ? 'empty' :
                        input.value === 'Plan a project' ? 'matches' : 'other';
                    const button = document.querySelector(buttonSelector);
                    const rect = button?.getBoundingClientRect();
                    const center = rect && document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2);
                    const centerHit = center?.closest(buttonSelector) ? 'button' : center?.tagName || 'none';
                    const panel = document.getElementById('omh-ios-file-menu');
                    marker.textContent = 'Simulator draft: ' + status + '; clicks: ' + clicks + '; pointer releases: ' + pointerUps +
                        '; attachment click/up/down: ' + [fileClicks,fileUps,fileDowns].join('/') +
                        '; target: ' + fileTarget + '; document event: ' + lastDocumentEvent + '; center hit: ' + centerHit +
                        '; expanded: ' + (button?.getAttribute('aria-expanded') ?? 'missing') +
                        '; disabled: ' + Boolean(button?.disabled) + '; menu: ' + Boolean(panel?.getClientRects().length) +
                        '; desktop palette: ' + Boolean(document.querySelector('.omh-shell.native-design')) +
                        '; silver composer: ' + Boolean(document.querySelector('.composer .orb-black')) +
                        '; purple reply: ' + Boolean(document.querySelector('.message.assistant .orb-purple'));
                };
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
                        setTimeout(update, 100);
                    }, true);
                }
                update();
                let sampleCount = 0;
                const sampler = setInterval(() => {
                    update();
                    if (++sampleCount >= 90) clearInterval(sampler);
                }, 500);
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
            configuration.userContentController.addUserScript(script)
        }
        #endif
        let web: WKWebView
        #if DEBUG && targetEnvironment(simulator)
        if runtime.url.absoluteString == "https://[::1]:4443",
           ProcessInfo.processInfo.arguments.contains("-OMHInspectSimulatorComposer") {
            web = FixtureTouchWebView(frame: .zero, configuration: configuration)
        } else {
            web = WKWebView(frame: .zero, configuration: configuration)
        }
        #else
        web = WKWebView(frame: .zero, configuration: configuration)
        #endif
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: runtime.url, cachePolicy: .reloadIgnoringLocalCacheData))
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        guard context.coordinator.personalModelRevision != personalModelRevision else { return }
        context.coordinator.personalModelRevision = personalModelRevision
        context.coordinator.personalProvider.cancelPending()
        uiView.evaluateJavaScript("window.dispatchEvent(new Event('omh-ios-provider-change'))")
    }
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.personalProvider.stop()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "omhPersonalProvider", contentWorld: .page)
        web.stopLoading(); web.navigationDelegate = nil
    }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let runtime: Runtime
        let issue: (String) -> Void
        let ready: () -> Void
        let personalProvider: PersonalProviderBridge
        var personalModelRevision: UUID
        init(_ runtime: Runtime, _ revision: UUID, _ ready: @escaping () -> Void, _ issue: @escaping (String) -> Void) {
            self.runtime = runtime
            self.issue = issue
            self.ready = ready
            self.personalModelRevision = revision
            self.personalProvider = PersonalProviderBridge(trustedOrigin: runtime.accepts)
        }
        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.targetFrame != nil && runtime.accepts(action.request.url) ? .allow : .cancel)
        }
        func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            decisionHandler(runtime.accepts(response.response.url) ? .allow : .cancel)
        }
        private func normalizedHost(_ host: String?) -> String? {
            guard let host else { return nil }
            return (host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host).lowercased()
        }
        func webView(_ view: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let p = challenge.protectionSpace
            if p.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                completionHandler(.performDefaultHandling, nil); return
            }
            guard p.authenticationMethod == NSURLAuthenticationMethodHTTPBasic,
                  p.protocol == "https", normalizedHost(p.host) == normalizedHost(runtime.url.host),
                  p.port == runtime.port, p.realm == "OpenMind Harness", challenge.previousFailureCount == 0 else {
                completionHandler(.cancelAuthenticationChallenge, nil); return
            }
            completionHandler(.useCredential, URLCredential(user: "omh", password: runtime.token, persistence: .none))
        }
        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { ready() }
        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            Task { @MainActor in self.issue("Check the HTTPS address, trusted certificate and runtime token.") }
        }
    }
}
