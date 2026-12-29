import Foundation
import Security
import SwiftUI

extension PersonalProvider {
    static func stored() -> Self? { ProviderProfiles.load()?.current }

    func save() -> Bool {
        guard let snapshot = ProviderProfiles.load() else { return false }
        var updated = snapshot
        guard updated.updateModel(self) else { return false }
        return updated.commit(replacing: snapshot)
    }
}

private extension ProviderProfiles {
    static func load() -> Self? {
        read(Keys.get(PersonalProvider.account))
    }

    func commit(replacing snapshot: Self) -> Bool {
        guard Self.load() == snapshot else { return false }
        if profiles.isEmpty { return Keys.remove(PersonalProvider.account) }
        guard let json = encoded() else { return false }
        if snapshot.profiles.isEmpty {
            // Keys.get can also return nil while the device is locked. Do not
            // overwrite an existing item that could not be read at form open.
            let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: Keys.service, kSecAttrAccount as String: PersonalProvider.account,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                kSecValueData as String: Data(json.utf8)]
            return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        }
        return Keys.save(json, account: PersonalProvider.account)
    }
}

struct PersonalProviderSettings: View {
    @Environment(\.dismiss) private var dismiss
    var changed: () -> Void
    @State private var snapshot: ProviderProfiles?
    @State private var editingID: UUID?
    @State private var profileName = ""
    @State private var url = ""
    @State private var model = ProviderModelDraft()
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
                Section("Profile") {
                    TextField("Profile name (optional)", text: $profileName)
                        .accessibilityIdentifier("personal-profile-name")
                    Text("Save provider activates this profile. Switching accounts clears the current personal chat and draft.")
                        .font(.footnote)
                }
                if let issue { Text(issue).foregroundStyle(.red).accessibilityIdentifier("personal-provider-error") }
                Button("Save provider") { save() }
            }
            .accessibilityIdentifier("personal-provider-form")
            // Keep removal stationary while discovery adds result rows.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let editingID, let snapshot {
                    Button("Remove provider", role: .destructive) {
                        var updated = snapshot
                        updated.remove(editingID)
                        guard updated.commit(replacing: snapshot) else {
                            issue = "Could not remove the profile. Reopen Models and try again."
                            return
                        }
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
                guard snapshot == nil else { return }
                guard let profiles = ProviderProfiles.load() else {
                    issue = "Saved profiles could not be read. No changes were made."
                    return
                }
                snapshot = profiles
                edit(profiles.profile(profiles.activeID))
            }
            .onDisappear { clearLookup() }
            .navigationTitle("Models")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { clearLookup(); dismiss() } }
                if !editingKey, let snapshot, !snapshot.profiles.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            ForEach(snapshot.profiles) { row in
                                Button { edit(row) } label: {
                                    Label(title(row), systemImage: snapshot.activeID == row.id ? "checkmark.circle" : "person")
                                }
                            }
                            Button("Add profile") { edit(nil) }
                        } label: { Label("Profiles", systemImage: "person.2") }
                        .accessibilityIdentifier("personal-profiles")
                    }
                }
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

    private func title(_ row: ProviderProfiles.Profile) -> String {
        let index = (snapshot?.profiles.firstIndex(where: { $0.id == row.id }) ?? 0) + 1
        let label = ProviderModelListing.resolve(row.provider.endpoint.absoluteString)?.label ?? "Custom API"
        return "\(index). " + (row.name.isEmpty ? label : row.name + " · " + label)
    }

    private func edit(_ row: ProviderProfiles.Profile?) {
        clearLookup()
        editingKey = false
        editingID = row?.id
        profileName = row?.name ?? ""
        url = row?.provider.endpoint.absoluteString ?? ""
        key = ""
        model = ProviderModelDraft(saved: row?.provider.model)
        issue = nil
        if let service, !tokenForExactAddress(service.chat).isEmpty { discover(service) }
    }

    private var addressInput: Binding<String> {
        Binding(get: { url }, set: { value in
            guard value != url else { return }
            clearLookup()
            key = ""
            model = ProviderModelDraft()
            issue = nil
            url = value
            if let service = ProviderModelListing.resolve(address),
               let saved = snapshot?.profile(editingID)?.provider,
               service.chat == saved.endpoint.absoluteString {
                model = ProviderModelDraft(saved: saved.model)
                discover(service, delayed: true)
            }
        })
    }

    private var keyInput: Binding<String> {
        Binding(get: { key }, set: { value in
            guard value != key else { return }
            clearLookup()
            model.changeKey()
            issue = nil
            key = value
            if let service, !tokenForExactAddress(service.chat).isEmpty {
                if value.isEmpty {
                    model = ProviderModelDraft(saved: snapshot?.profile(editingID)?.provider.model)
                }
                discover(service, delayed: true)
            }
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
        snapshot?.token(for: editingID, chat: address, input: key) ?? ""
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
                guard lookupEpoch.accepts(ticket), !Task.isCancelled, let snapshot,
                      ProviderProfiles.load() == snapshot else { return }
                let result = try await NativeRuntimeChatClient.discoverModels(service, key: token)
                guard !Task.isCancelled, lookupEpoch.accepts(ticket), address == current, ProviderProfiles.load() == snapshot else { return }
                modelChoices = result.ids
                if result.ids.isEmpty { lookupNotice = "No matching models listed. You can still enter an exact ID." }
                else if result.partial { lookupNotice = "Showing a partial provider-reported list. Enter any unlisted model ID manually." }
                else { lookupNotice = "Chat support and usage aren’t verified." }
            } catch {
                guard !Task.isCancelled, lookupEpoch.accepts(ticket), address == current, ProviderProfiles.load() == snapshot else { return }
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
        guard let snapshot else { issue = "Reopen Models before saving."; return }
        var updated = snapshot
        guard updated.activate(editingID, name: profileName, provider: provider) else {
            issue = "Use a unique account and a profile name of up to 60 characters."
            return
        }
        guard updated.commit(replacing: snapshot) else {
            issue = "Could not save this profile in Keychain. Reopen Models and try again."
            return
        }
        clearLookup()
        key = ""
        changed()
        dismiss()
    }
}
