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
              parts.path.hasSuffix("/chat/completions"),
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

    var body: some View {
        NavigationStack {
            Form {
                Section("OpenAI-compatible API") {
                    TextField("HTTPS chat completions URL", text: $url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Model ID", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Bearer key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("Use the full HTTPS URL ending in /chat/completions. Your key stays in this device’s Keychain.")
                }
                if let issue { Text(issue).foregroundStyle(.red).accessibilityIdentifier("personal-provider-error") }
                Button("Save provider") { save() }
                if PersonalProvider.stored() != nil {
                    Button("Remove provider", role: .destructive) {
                        guard Keys.remove(PersonalProvider.account) else { issue = "Could not remove the key from Keychain."; return }
                        changed()
                        dismiss()
                    }
                }
            }
            .navigationTitle("Custom model provider")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func save() {
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelID = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let entered = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // Never send the previous key to a changed URL.
        let existing = PersonalProvider.stored()
        let token = entered.isEmpty && existing?.endpoint.absoluteString == address ? (existing?.bearer ?? "") : entered
        guard let provider = PersonalProvider.parse(address, model: modelID, bearer: token) else {
            issue = "Enter a full HTTPS chat completions URL, model ID, and Bearer key."
            return
        }
        guard provider.save() else {
            issue = "Could not save the key in Keychain."; return
        }
        key = ""
        changed()
        dismiss()
    }
}
