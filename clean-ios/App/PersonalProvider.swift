import Foundation
import Security
import SwiftUI

struct PersonalProvider {
    static let account = "personal-model-bearer"

    let endpoint: URL
    let model: String
    let bearer: String

    static func parse(_ address: String, model: String, bearer: String) -> Self? {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, !address.contains("\\"),
              !address.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              (parts.path.hasSuffix("/chat/completions") || parts.path.hasSuffix("/messages")),
              let endpoint = parts.url,
              !model.isEmpty, model.utf8.count <= 256,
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
        return parse(value.address, model: value.model, bearer: value.bearer)
    }
}

struct PersonalProviderSettings: View {
    @Environment(\.dismiss) private var dismiss
    var changed: () -> Void
    @State private var url = PersonalProvider.stored()?.endpoint.absoluteString ?? ""
    @State private var model = PersonalProvider.stored()?.model ?? ""
    @State private var key = ""
    @State private var issue: String?
    @State private var modelChoices: [String] = []
    @State private var pickedModel: String?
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
                    SecureField("Bearer key", text: keyInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("Enter an HTTPS base URI, /chat/completions or /messages URL. Models load automatically using the key for this address only. Save stores it in Keychain.")
                }
                Section("Model") {
                    if let service {
                        Text("Models are listed by \(URL(string: service.list)?.host ?? "the provider"). Listing a model does not guarantee access.")
                            .font(.footnote)
                        Button(lookupEpoch.current == nil ? "Discover models" : "Looking up models…") {
                            discover(service)
                        }
                        .disabled(lookupEpoch.current != nil)
                        .accessibilityIdentifier("personal-model-discover")
                    } else {
                        Text("Model discovery isn’t supported for this endpoint. Enter its exact model ID below.")
                            .font(.footnote)
                    }
                    if !modelChoices.isEmpty {
                        Menu("Choose model · " + (service?.label ?? "Custom API")) {
                            ForEach(modelChoices, id: \.self) { id in
                                Button { model = id; pickedModel = id } label: {
                                    if model == id { Label(id, systemImage: "checkmark") }
                                    else { Text(verbatim: id) }
                                }
                            }
                        }
                        .accessibilityIdentifier("personal-model-choices")
                    }
                    TextField("Model ID", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if let lookupNotice { Text(lookupNotice).font(.footnote) }
                }
                if let issue { Text(issue).foregroundStyle(.red).accessibilityIdentifier("personal-provider-error") }
                Button("Save provider") { save() }
                if PersonalProvider.stored() != nil {
                    Button("Remove provider", role: .destructive) {
                        guard Keys.remove(PersonalProvider.account) else { issue = "Could not remove the key from Keychain."; return }
                        clearLookup()
                        changed()
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let service, !tokenForExactAddress(service.chat).isEmpty { discover(service) }
            }
            .onDisappear { clearLookup() }
            .navigationTitle("Custom model provider")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { clearLookup(); dismiss() } }
            }
        }
    }

    private var addressInput: Binding<String> {
        Binding(get: { url }, set: { value in
            guard value != url else { return }
            clearLookup()
            key = ""
            model = ""
            pickedModel = nil
            url = value
        })
    }

    private var keyInput: Binding<String> {
        Binding(get: { key }, set: { value in
            guard value != key else { return }
            clearLookup()
            if pickedModel == model { model = "" }
            pickedModel = nil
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
                else { lookupNotice = "Choose a provider-reported model, or enter an exact ID. Chat support and usage aren’t verified." }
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
        let modelID = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = tokenForExactAddress(address)
        guard let provider = PersonalProvider.parse(address, model: modelID, bearer: token) else {
            issue = "Enter a valid HTTPS address, model ID and API key."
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
