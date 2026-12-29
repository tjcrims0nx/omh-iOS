import Foundation

struct PersonalProvider: Equatable, Codable {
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
              bearer.range(of: #"\A[A-Za-z0-9._~+/-]+=*\z"#, options: .regularExpression) != nil else { return nil }
        return Self(endpoint: endpoint, model: model, bearer: bearer)
    }
}

/// A single Keychain item keeps profiles and the active selection atomic.
/// The old single-record format remains readable until the first explicit save.
struct ProviderProfiles: Codable, Equatable {
    struct Profile: Codable, Identifiable, Equatable {
        let id: UUID
        let name: String
        let provider: PersonalProvider
    }

    private struct Legacy: Decodable {
        let address: String
        let model: String
        let bearer: String
    }

    private var version = 1
    private(set) var profiles: [Profile] = []
    private(set) var activeID: UUID?

    var current: PersonalProvider? { profile(activeID)?.provider }

    func profile(_ id: UUID?) -> Profile? { profiles.first { $0.id == id } }

    static func read(_ json: String?) -> Self? {
        guard let json else { return Self() }
        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        if let header = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           header["version"] == nil, header["profiles"] == nil,
           let old = try? decoder.decode(Legacy.self, from: data),
           let provider = PersonalProvider.parse(old.address, model: old.model, bearer: old.bearer, allowPending: true) {
            // Stable while repeated reads still see the original unmodified item.
            let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
            return Self(profiles: [Profile(id: id, name: "", provider: provider)], activeID: id)
        }
        guard let state = try? decoder.decode(Self.self, from: data),
              state.version == 1,
              Set(state.profiles.map(\.id)).count == state.profiles.count,
              state.activeID == nil || state.current != nil,
              state.profiles.allSatisfy({ row in
                  let p = row.provider
                  return validName(row.name) && PersonalProvider.parse(p.endpoint.absoluteString, model: p.model,
                      bearer: p.bearer, allowPending: true) == p
              }) else { return nil }
        return state
    }

    func encoded() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func validName(_ text: String) -> Bool {
        text.count <= 60 && text.rangeOfCharacter(from: .controlCharacters) == nil
    }

    func token(for id: UUID?, chat: String, input: String) -> String {
        if !input.isEmpty { return input.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let saved = profile(id)?.provider, saved.endpoint.absoluteString == chat else { return "" }
        return saved.bearer
    }

    mutating func activate(_ id: UUID?, name: String, provider: PersonalProvider) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validName(name),
              !profiles.contains(where: { $0.id != id && $0.provider.endpoint == provider.endpoint
                  && $0.provider.bearer == provider.bearer }) else { return false }
        if let id {
            guard let index = profiles.firstIndex(where: { $0.id == id }) else { return false }
            profiles[index] = Profile(id: id, name: name, provider: provider)
            activeID = id
        } else {
            let row = Profile(id: UUID(), name: name, provider: provider)
            profiles.append(row)
            activeID = row.id
        }
        return true
    }

    // A delayed composer selection can update only the current credential.
    mutating func updateModel(_ provider: PersonalProvider) -> Bool {
        guard let row = profile(activeID), row.provider.endpoint.absoluteString == provider.endpoint.absoluteString,
              row.provider.bearer == provider.bearer else { return false }
        return activate(row.id, name: row.name, provider: provider)
    }

    mutating func remove(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        if activeID == id { activeID = nil }
    }
}
