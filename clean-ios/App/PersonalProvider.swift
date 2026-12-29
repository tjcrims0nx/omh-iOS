import Foundation
import Security
import SwiftUI

struct PersonalProvider: Equatable {
    static let account = "personal-model-bearer"

    let endpoint: URL
    let model: String
    let bearer: String

    static func parse(_ address: String, model: String, bearer: String, allowPending: Bool = false) -> Self? {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, !address.contains("\\"),
              !address.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              (parts.path.hasSuffix("/chat/completions") || parts.path.hasSuffix("/messages")),
              let endpoint = parts.url,
              (allowPending || !model.isEmpty), model.utf8.count <= 256,
              !model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              bearer.utf8.count <= 8192,
              bearer.range(of: #"^[A-Za-z0-9._~+/-]+=*$"#, options: .regularExpression) != nil else { return nil }
        return Self(endpoint: endpoint, model: model, bearer: bearer)
    }

    private struct Record: Codable { let address: String; let model: String; let bearer: String }

    func save() -> Bool {
        let record = Record(address: endpoint.absoluteString, model: model, bearer: bearer)
        guard let data = try? JSONEncoder().encode(record), let json = String(data: data, encoding: .utf8) else { return false }
        return Keys.save(json, account: Self.account)
    }

    static func stored() -> Self? {
        guard let record = Keys.get(account),
              let data = record.data(using: .utf8),
              let value = try? JSONDecoder().decode(Record.self, from: data) else { return nil }
        return parse(value.address, model: value.model, bearer: value.bearer, allowPending: true)
    }
}

struct PersonalProviderSettings: View {
    @Environment(\.dismiss) private var dismiss
    var changed: () -> Void
    @State private var url = PersonalProvider.stored()?.endpoint.absoluteString ?? ""
    @State private var model = ProviderModelDraft(saved: PersonalProvider.stored()?.model)
    @State private var key = ""
    @State private var issue: String?
    @State private var modelChoices: [String] = []
    @FocusState private var editingKey: Bool
    @State private var lookupNotice: String?
    @State private var lookupEpoch = ModelLookupEpoch()
    @State private var lookupTask: Task<Void, Never>?
    private var address: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var service: ProviderModelListing? { ProviderModelListing.resolve(address) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Provider") {
                    Menu(service?.label ?? "Choose provider") {
                        ForEach(ProviderModelListing.allCases, id: \.self) { preset in
                            Button(preset.label) { addressInput.wrappedValue = preset.chat }
                        }
                        Button("Custom endpoint") { addressInput.wrappedValue = "" }
                    }
                    TextField("HTTPS chat completions URL", text: addressInput)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    // Keep the saved selection beside its account, ahead of asynchronous catalog rows.
                    TextField("Model ID", text: $model.id)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("personal-model-id")
                        .accessibilityHint("Optional. Enter an exact model ID or choose a detected model in chat.")
                    SecureField("Bearer key", text: keyInput)
                        .focused($editingKey)
                        .submitLabel(.done)
                        .onSubmit { editingKey = false }
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("HTTPS base URI, /chat/completions or /messages. Models load using this address’s key only. Leave Model ID blank to choose in chat. Save stores the key in Keychain.")
                }
                Section("Model discovery") {
                    if let service {
                        Text("Models are listed by \(URL(string: service.list)?.host ?? "the provider"). Listing a model does not guarantee access.")
                            .font(.footnote)
                        Button(lookupEpoch.current == nil ? "Discover models" : "Looking up models…") {
                            discover(service)
                        }
                        .disabled(lookupEpoch.current != nil)
                        .accessibilityIdentifier("personal-model-discover")
                    } else {
                        Text("Model discovery isn’t supported for this endpoint. Enter its exact model ID above.")
                            .font(.footnote)
                    }
                    if !modelChoices.isEmpty {
                        Text("Found \(modelChoices.count) models. Save, then choose one beside + in chat.")
                            .accessibilityIdentifier("personal-catalog-ready")
                        DisclosureGroup("Detected models") {
                            ForEach(modelChoices, id: \.self) { id in Text(verbatim: id).font(.footnote) }
                        }
                    }
                    if let lookupNotice { Text(lookupNotice).font(.footnote) }
                }
                if let issue { Text(issue).foregroundStyle(.red).accessibilityIdentifier("personal-provider-error") }
                Button("Save provider") { save() }
            }
            .accessibilityIdentifier("personal-provider-form")
            // Keep removal stationary while discovery adds result rows.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if PersonalProvider.stored() != nil {
                    Button("Remove provider", role: .destructive) {
                        guard Keys.remove(PersonalProvider.account) else { issue = "Could not remove the key from Keychain."; return }
                        clearLookup()
                        changed()
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .padding(.vertical, 6)
                    .background(.bar)
                }
            }
            .onAppear {
                if let service, !tokenForExactAddress(service.chat).isEmpty { discover(service) }
            }
            .onDisappear { clearLookup() }
            .navigationTitle("Models")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { clearLookup(); dismiss() } }
                if editingKey {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { editingKey = false }
                            .accessibilityHint("Dismiss the keyboard without saving the provider")
                            .accessibilityIdentifier("personal-key-done")
                    }
                }
            }
        }
    }

    private var addressInput: Binding<String> {
        Binding(get: { url }, set: { value in
            guard value != url else { return }
            clearLookup()
            key = ""
            model = ProviderModelDraft()
            issue = nil
            url = value
        })
    }

    private var keyInput: Binding<String> {
        Binding(get: { key }, set: { value in
            guard value != key else { return }
            clearLookup()
            model.changeKey()
            issue = nil
            key = value
            if let service, !value.isEmpty { discover(service, delayed: true) }
        })
    }

    private func clearLookup() {
        lookupEpoch.invalidate()
        lookupTask?.cancel()
        lookupTask = nil
        modelChoices = []
        lookupNotice = nil
    }

    private func tokenForExactAddress(_ address: String) -> String {
        let entered = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !entered.isEmpty { return entered }
        guard let saved = PersonalProvider.stored(), saved.endpoint.absoluteString == address else { return "" }
        return saved.bearer
    }

    private func discover(_ service: ProviderModelListing, delayed: Bool = false) {
        clearLookup()
        let current = address, token = tokenForExactAddress(service.chat)
        guard ProviderModelListing.resolve(current) == service, !token.isEmpty else {
            lookupNotice = "Enter this endpoint’s key to list its models."; return
        }
        let ticket = lookupEpoch.begin()
        lookupTask = Task { @MainActor in
            defer { if lookupEpoch.accepts(ticket) { lookupEpoch.finish(ticket); lookupTask = nil } }
            do {
                if delayed { try await Task.sleep(nanoseconds: 850_000_000) }
                guard lookupEpoch.accepts(ticket), !Task.isCancelled else { return }
                let result = try await NativeRuntimeChatClient.discoverModels(service, key: token)
                guard !Task.isCancelled, lookupEpoch.accepts(ticket), address == current else { return }
                modelChoices = result.ids
                if result.ids.isEmpty { lookupNotice = "No matching models listed. You can still enter an exact ID." }
                else if result.partial { lookupNotice = "Showing a partial provider-reported list. Enter any unlisted model ID manually." }
                else { lookupNotice = "Chat support and usage aren’t verified." }
            } catch {
                guard !Task.isCancelled, lookupEpoch.accepts(ticket), address == current else { return }
                if let failure = error as? ProviderModelListing.ListingFailure {
                    lookupNotice = failure.notice
                } else {
                    lookupNotice = "Could not load the model list. You can still enter an exact ID."
                }
            }
        }
    }

    private func save() {
        guard let address = service?.chat else { issue = "Enter a valid HTTPS provider URI."; return }
        let modelID = model.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = tokenForExactAddress(address)
        guard let provider = PersonalProvider.parse(address, model: modelID, bearer: token, allowPending: true) else {
            issue = "Enter a valid HTTPS address and API key."
            return
        }
        guard provider.save() else {
            issue = "Could not save the key in Keychain."; return
        }
        clearLookup()
        key = ""
        changed()
        dismiss()
    }
}
