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

@MainActor
private struct Workspace: View {
    private enum RuntimeField: Hashable { case address }
    private enum LoadPhase: Equatable { case opening, ready, failed(String) }
    private enum Sheet: String, Identifiable {
        case connection, provider, bridge
        var id: String { rawValue }
    }
    @FocusState private var runtimeField: RuntimeField?
    @AppStorage("runtimeAddress") private var address = ""
    @State private var runtime: Runtime?
    @State private var pendingRuntime: Runtime?
    @State private var sheet: Sheet?
    @State private var setupInWorkspace = false
    @State private var didRestore = false
    @State private var entry = ""
    @State private var token = ""
    @State private var issue: String?
    @State private var loadPhase = LoadPhase.opening
    @State private var revision = UUID()
    @State private var model: NativeChatModel?

    var body: some View {
        ZStack {
            if let model, loadPhase == .ready, !setupInWorkspace {
                NativeChatView(model: model, onSettings: configure,
                               onProviderSettings: { sheet = .provider },
                               onBridge: { sheet = .bridge })
            } else {
                NavigationStack {
                    setupOrStartup
                        .navigationTitle(setupInWorkspace ? "Runtime connection" : "OpenMind")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItemGroup(placement: .navigationBarTrailing) {
                                Button("Model") { sheet = .provider }.accessibilityLabel("Custom model provider")
                                Button("Bridge") { sheet = .bridge }
                            }
                            ToolbarItem(placement: .navigationBarLeading) {
                                if setupInWorkspace { Button("Cancel") { closeSetup() } }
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
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { sheet = nil }
                            }
                        }
                }.onDisappear { token = "" }
            }
        }
        .onAppear {
            guard !didRestore else { return }
            didRestore = true
            guard let url = Runtime.endpoint(address),
                  let saved = Keys.get("runtime:" + url.absoluteString) else { return }
            begin(Runtime(url: url, token: saved))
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
            if authenticated {
                loadPhase = .ready
            } else {
                let detail = candidate.status ?? ""
                candidate.disconnect()
                model = nil
                loadPhase = .failed(detail.isEmpty ? "Check the HTTPS address, certificate and runtime token." : detail)
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var setupOrStartup: some View {
        if setupInWorkspace {
            connectionForm
        } else if runtime == nil {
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

    private func begin(_ connection: Runtime?) {
        model?.disconnect()
        model = nil
        loadPhase = .opening
        runtime = connection
        revision = UUID()
    }

    private func finishConnection() {
        guard let next = pendingRuntime else { return }
        pendingRuntime = nil
        begin(next)
    }
    private let openingStatus = "Connecting to the trusted HTTPS runtime…"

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
                    Button("Retry") { begin(runtime) }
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
                address = ""; pendingRuntime = nil; begin(nil); sheet = nil
            } }
        }
    }
    private func configure() {
        entry = address; token = ""; issue = nil
        if runtime == nil { setupInWorkspace = true }
        else { sheet = .connection }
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
            sheet = nil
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
