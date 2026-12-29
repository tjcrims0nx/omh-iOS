import SwiftUI
import UIKit
import Security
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
    static func endpoint(_ text: String) -> URL? {
        guard let u = URL(string: text), isValidEndpoint(u),
              u.query == nil, u.fragment == nil, u.path.isEmpty || u.path == "/" else { return nil }
        return u
    }
}

// Standalone launch diagnostics can only record closed-set events. There is no
// guest, terminal renderer, or local process in this target. Never accept raw
// URLs, credentials, provider responses, or arbitrary error strings here.
struct StandaloneStartupJournal {
    enum Event: String {
        case previewOpened = "Native standalone preview opened."
        case localRuntimeNotBundled = "Local runtime and terminal are not bundled."
        case noSavedConnection = "No saved remote connection."
        case savedConnectionFound = "Saved remote configuration found."
        case remoteOpening = "Authenticating trusted remote runtime."
        case remoteFailed = "Remote runtime connection failed."
        case remoteAuthenticated = "Remote runtime authenticated."
        case remoteDisconnected = "Remote runtime disconnected."
    }

    private(set) var events: [Event] = []
    private let limit = 64

    mutating func record(_ event: Event) {
        events.append(event)
        if events.count > limit { events.removeFirst(events.count - limit) }
    }

    private func format(_ events: ArraySlice<Event>) -> String {
        events.map { "[workspace] " + $0.rawValue }.joined(separator: "\n")
    }

    var recentText: String { format(events.suffix(5)) }
    var fullText: String { format(events[...]) }
}

@MainActor
private struct Workspace: View {
    private enum LoadPhase: Equatable { case opening, ready, failed(String) }
    private enum Sheet: String, Identifiable {
        case connection, provider, bridge, startupLog
        var id: String { rawValue }
    }
    @AppStorage("runtimeAddress") private var address = ""
    @State private var runtime: Runtime?
    @State private var pendingRuntime: Runtime?
    @State private var canUseSavedConnection = false
    @State private var sheet: Sheet?
    @State private var startupJournal = StandaloneStartupJournal()
    @State private var connectionStartedAt: Date?
    @State private var didRestore = false
    @State private var entry = ""
    @State private var token = ""
    @State private var issue: String?
    @State private var loadPhase = LoadPhase.opening
    @State private var revision = UUID()
    @State private var model: NativeChatModel?

    var body: some View {
        ZStack {
            if let model, loadPhase == .ready {
                NativeChatView(model: model, onSettings: configure,
                               onProviderSettings: { sheet = .provider },
                               onBridge: { sheet = .bridge })
            } else {
                NavigationStack {
                    setupOrStartup
                        .navigationTitle("")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Label("Standalone", systemImage: "circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(startupMuted)
                                    .accessibilityLabel("Native standalone preview")
                            }
                            ToolbarItemGroup(placement: .navigationBarTrailing) {
                                Button("Model") { sheet = .provider }.accessibilityLabel("Custom model provider")
                                Button("Bridge") { sheet = .bridge }
                            }
                        }
                }
            }
        }
        .sheet(item: $sheet, onDismiss: finishConnection) { active in
            switch active {
            case .bridge:
                BridgeView()
            case .provider:
                PersonalProviderSettings {
                    if loadPhase == .ready { model?.providerSettingsDidChange() }
                }
            case .connection:
                NavigationStack {
                    connectionForm.navigationTitle("Runtime connection")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { closeSetup() }
                            }
                        }
                }.onDisappear {
                    token = ""
                    issue = nil
                }
            case .startupLog:
                startupLogSheet
            }
        }
        .onAppear {
            guard !didRestore else { return }
            didRestore = true
            startupJournal.record(.previewOpened)
            startupJournal.record(.localRuntimeNotBundled)
            if let saved = savedConnection() {
                startupJournal.record(.savedConnectionFound)
                begin(saved)
            } else {
                startupJournal.record(.noSavedConnection)
            }
        }
        .task(id: revision) {
            let current = revision
            guard let runtime, loadPhase == .opening else { return }
            let candidate = NativeChatModel(runtimeURL: runtime.url, runtimeToken: runtime.token)
            model = candidate
            let authenticated = await candidate.reloadProviders()
            guard current == revision, !Task.isCancelled, model === candidate else {
                candidate.disconnect()
                return
            }
            guard authenticated else {
                let message = candidate.status ?? ""
                fail(candidate, attempted: runtime, message: message.isEmpty
                     ? "Check the HTTPS address, certificate and runtime token." : message)
                return
            }
            // Accept a replacement only after its own authenticated catalog succeeds.
            // There is no suspension between the generation check above and this commit.
            let account = "runtime:" + runtime.url.absoluteString
            guard Keys.get(account) == runtime.token || Keys.save(runtime.token, account: account) else {
                fail(candidate, attempted: runtime, message: "Connected, but the token could not be saved in Keychain.")
                return
            }
            address = runtime.url.absoluteString
            startupJournal.record(.remoteAuthenticated)
            connectionStartedAt = nil
            loadPhase = .ready
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var setupOrStartup: some View {
        if runtime == nil {
            startupPanel(connecting: false)
        } else {
            switch loadPhase {
            case .failed(let detail):
                startupPanel(connecting: false, failure: detail)
            case .opening, .ready:
                startupPanel(connecting: true)
                    .onAppear {
                        if UIAccessibility.isVoiceOverRunning {
                            UIAccessibility.post(notification: .announcement, argument: openingStatus)
                        }
                    }
            }
        }
    }

    private func savedConnection() -> Runtime? {
        guard let url = Runtime.endpoint(address),
              let saved = Keys.get("runtime:" + url.absoluteString), !saved.isEmpty else { return nil }
        return Runtime(url: url, token: saved)
    }

    private func fail(_ candidate: NativeChatModel, attempted: Runtime, message: String) {
        candidate.disconnect()
        model = nil
        // Do not silently send anything to another runtime. Recovery is an explicit tap.
        canUseSavedConnection = savedConnection().map { $0 != attempted } ?? false
        startupJournal.record(.remoteFailed)
        connectionStartedAt = nil
        loadPhase = .failed(message)
    }

    private func useSavedConnection() {
        guard let saved = savedConnection() else {
            canUseSavedConnection = false
            loadPhase = .failed("No saved connection is available. Edit the connection to continue.")
            return
        }
        begin(saved)
    }

    private func begin(_ connection: Runtime?) {
        canUseSavedConnection = false
        model?.disconnect()
        model = nil
        loadPhase = .opening
        runtime = connection
        revision = UUID()
        if connection != nil {
            connectionStartedAt = Date()
            startupJournal.record(.remoteOpening)
        } else {
            connectionStartedAt = nil
            startupJournal.record(.remoteDisconnected)
        }
    }

    private func finishConnection() {
        guard let next = pendingRuntime else { return }
        pendingRuntime = nil
        begin(next)
    }
    private let openingStatus = "Connecting to the trusted HTTPS runtime…"

    private let startupBase = Color(red: 16.0 / 255, green: 13.0 / 255, blue: 23.0 / 255)
    private let startupSurface = Color(red: 35.0 / 255, green: 27.0 / 255, blue: 46.0 / 255)
    private let startupAccent = Color(red: 213.0 / 255, green: 164.0 / 255, blue: 1)
    private let startupMuted = Color(red: 187.0 / 255, green: 178.0 / 255, blue: 204.0 / 255)
    private let journalAccent = Color(red: 110.0 / 255, green: 1, blue: 155.0 / 255)

    private func startupPanel(connecting: Bool, failure: String? = nil) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 7) {
                        Text("OpenMind")
                            .font(.largeTitle.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        Text("Harness · native standalone preview")
                            .font(.subheadline)
                            .foregroundStyle(startupMuted)
                    }
                    .multilineTextAlignment(.center)
                    VStack(spacing: 12) {
                        if connecting {
                            ProgressView().tint(startupAccent).accessibilityHidden(true)
                        } else {
                            Image(systemName: failure != nil ? "exclamationmark.circle" : "terminal")
                                .font(.title2)
                                .foregroundStyle(startupAccent)
                                .accessibilityHidden(true)
                        }
                        Text(failure != nil ? "Runtime unavailable" : connecting ? openingStatus : "Local runtime not included in this preview.")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("workspace-startup-status")
                        if let failure {
                            Text(failure)
                                .font(.subheadline)
                                .foregroundStyle(startupMuted)
                                .multilineTextAlignment(.center)
                                .accessibilityIdentifier("workspace-startup-error")
                        } else if !connecting {
                            Text("Connect to a trusted remote runtime to open the workspace.")
                                .font(.subheadline)
                                .foregroundStyle(startupMuted)
                                .multilineTextAlignment(.center)
                        }
                        if connecting, let connectionStartedAt {
                            Text(connectionStartedAt, style: .timer)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(startupMuted)
                                .accessibilityLabel("Connection elapsed time")
                        }
                    }
                    VStack(spacing: 10) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { terminalAndLogActions }
                                .fixedSize(horizontal: true, vertical: false)
                            VStack(spacing: 10) { terminalAndLogActions }
                        }
                        .buttonStyle(.bordered)
                        .tint(startupAccent)
                        Text("Terminal requires a bundled on-device runtime.")
                            .font(.caption)
                            .foregroundStyle(startupMuted)
                            .multilineTextAlignment(.center)
                    }
                    if failure != nil {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { recoveryActions }
                                .fixedSize(horizontal: true, vertical: false)
                            VStack(spacing: 12) { recoveryActions }
                        }
                        if canUseSavedConnection {
                            Button("Use saved connection") { useSavedConnection() }
                                .buttonStyle(.bordered)
                                .tint(startupAccent)
                                .controlSize(.large)
                                .accessibilityIdentifier("workspace-use-saved-runtime")
                        }
                    } else if !connecting {
                        VStack(spacing: 4) {
                            Text("Optional remote connection")
                                .font(.caption).foregroundStyle(startupMuted)
                            Button("Connect runtime") { configure() }
                                .buttonStyle(.borderedProminent)
                                .tint(startupAccent).foregroundStyle(startupBase)
                                .controlSize(.large)
                        }
                    }
                    recentStartupLog
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .frame(minHeight: geometry.size.height)
            }
            .background {
                RadialGradient(colors: [startupSurface, startupBase],
                               center: .center, startRadius: 20, endRadius: 460)
                    .ignoresSafeArea()
            }
        }
    }

    @ViewBuilder private var terminalAndLogActions: some View {
        Button(action: {}) {
            Label("Terminal", systemImage: "terminal").frame(minHeight: 44)
        }
        .disabled(true)
        .accessibilityHint("Unavailable: local runtime is not bundled")
        .accessibilityIdentifier("workspace-terminal-unavailable")
        Button {
            sheet = .startupLog
        } label: {
            Label("Full log", systemImage: "doc.text").frame(minHeight: 44)
        }
        .accessibilityIdentifier("workspace-full-log")
    }

    @ViewBuilder private var recoveryActions: some View {
        Button("Retry") { begin(runtime) }
            .buttonStyle(.borderedProminent)
            .tint(startupAccent).foregroundStyle(startupBase)
            .controlSize(.large)
        Button("Edit connection") { configure() }
            .buttonStyle(.bordered)
            .tint(startupAccent)
            .controlSize(.large)
    }

    private var recentStartupLog: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Startup log")
                .font(.caption.weight(.semibold))
                .foregroundStyle(startupMuted)
            Text(verbatim: startupJournal.recentText)
                .font(.callout.monospaced())
                .foregroundStyle(startupMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("workspace-startup-log-preview")
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
        .background(startupSurface.opacity(0.76), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(journalAccent.opacity(0.75), lineWidth: 1)
        }
    }

    private var startupLogSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Startup events only. URLs, credentials and response content are not recorded.")
                        .font(.subheadline).foregroundStyle(startupMuted)
                    Text(verbatim: startupJournal.fullText)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("workspace-startup-log-full")
                }
                .padding(20)
                .foregroundStyle(.white)
            }
            .background(startupBase.ignoresSafeArea())
            .navigationTitle("Startup log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { sheet = nil }
                }
            }
        }
    }

    private var connectionForm: some View {
        Form {
            RuntimeAddressField(address: $entry)
            // A runtime URL and access token are not a Passwords login form.
            // Use the same masked UIKit input on both device families.
            RuntimeTokenField(token: $token)
            if let issue { Text(issue).foregroundStyle(.red).accessibilityIdentifier("runtime-connect-error") }
            Button("Connect") { connect() }.accessibilityIdentifier("runtime-connect-submit")
            if runtime != nil { Button("Disconnect", role: .destructive) {
                address = ""; pendingRuntime = nil; begin(nil); sheet = nil
            } }
        }
    }
    private func configure() {
        entry = runtime?.url.absoluteString ?? address; token = ""; issue = nil
        sheet = .connection
    }
    private func closeSetup() {
        dismissRuntimeKeyboard()
        token = ""
        issue = nil
        pendingRuntime = nil
        sheet = nil
    }
    private func dismissRuntimeKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    private func connect() {
        guard let url = Runtime.endpoint(entry.trimmingCharacters(in: .whitespacesAndNewlines)),
              token.range(of: #"^[A-Za-z0-9_-]{32,128}$"#, options: .regularExpression) != nil else {
            issue = "Enter a root HTTPS address and its runtime token."; return
        }
        dismissRuntimeKeyboard()
        pendingRuntime = Runtime(url: url, token: token)
        sheet = nil
    }
}

// Opaque runtime keys aren't login passwords. Keep the OS secure keyboard and
// edit the draft through the delegate; the text stored on the UIKit control is
// only a cursor-length mask. Never copy the credential back into its text store.
struct RuntimeTokenField: UIViewRepresentable {
    @Binding var token: String

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = "Runtime access token"
        field.accessibilityLabel = "Runtime access token"
        field.isSecureTextEntry = true
        field.textContentType = nil
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.keyboardType = .asciiCapable
        field.returnKeyType = .done
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.delegate = context.coordinator
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.token = $token
        if !field.isFirstResponder { context.coordinator.retire(field) }
    }

    static func dismantleUIView(_ field: UITextField, coordinator: Coordinator) {
        coordinator.retire(field)
        field.delegate = nil
        field.resignFirstResponder()
    }

    func makeCoordinator() -> Coordinator { Coordinator(token: $token) }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var token: Binding<String>
        init(token: Binding<String>) { self.token = token }

        func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange, replacementString replacement: String) -> Bool {
            // A previously committed draft can be replaced by typing from the empty
            // field; the underlying key is not reinserted on focus or for AutoFill.
            let current = (field.text ?? "").isEmpty ? "" : token.wrappedValue
            let count = current.utf16.count
            guard range.location <= count, range.length <= count - range.location,
                  replacement.utf16.count <= 4096, let rangeInText = Range(range, in: current) else { return false }
            let next = current.replacingCharacters(in: rangeInText, with: replacement)
            guard next.utf16.count <= 4096 else { return false }
            token.wrappedValue = next
            field.text = String(repeating: "•", count: next.utf16.count)
            let cursor = range.location + replacement.utf16.count
            if let point = field.position(from: field.beginningOfDocument, offset: cursor) {
                field.selectedTextRange = field.textRange(from: point, to: point)
            }
            return false // UIKit must not insert the literal replacement.
        }

        func retire(_ field: UITextField) {
            field.text = nil
            field.placeholder = token.wrappedValue.isEmpty ? "Runtime access token" : "Token entered. Tap to replace."
        }

        func textFieldShouldEndEditing(_ field: UITextField) -> Bool { retire(field); return true }
        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            retire(field)
            field.resignFirstResponder()
            return false
        }
    }
}


/// Keep the URL's Done action local to the editing field. It must never
/// submit a connection, advance to the masked field or discard the draft.
struct RuntimeAddressField: UIViewRepresentable {
    @Binding var address: String

    func makeCoordinator() -> Coordinator { Coordinator(address: $address) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = "https://runtime.example"
        field.accessibilityLabel = field.placeholder
        field.keyboardType = .URL
        field.returnKeyType = .done
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.edited(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.address = $address
        if !field.isFirstResponder && field.text != address { field.text = address }
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var address: Binding<String>
        init(address: Binding<String>) { self.address = address }

        @objc func edited(_ field: UITextField) {
            guard field.markedTextRange == nil else { return }
            let next = field.text ?? ""
            if address.wrappedValue != next { address.wrappedValue = next }
        }

        func textFieldDidEndEditing(_ field: UITextField) { edited(field) }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            edited(field)
            return false
        }
    }
}
