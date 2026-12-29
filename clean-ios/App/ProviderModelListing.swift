import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum ProviderModelListing: CaseIterable, Hashable {
    case openAI, groq, gemini, deepSeek, together, openRouter, moonshot, glm, qwen, anthropic
    case custom(String), customMessages(String)
    static let allCases: [Self] = [.openAI,.anthropic,.gemini,.deepSeek,.groq,.together,.openRouter,.glm,.moonshot,.qwen]

    var label: String {
        switch self {
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Gemini"
        case .groq: return "Groq"
        case .deepSeek: return "DeepSeek"
        case .together: return "Together"
        case .openRouter: return "OpenRouter"
        case .moonshot: return "Kimi / Moonshot"
        case .glm: return "GLM / Z.AI"
        case .qwen: return "Qwen"
        case .custom, .customMessages: return URL(string: chat)?.host ?? "Custom API"
        }
    }
    var messagesAPI: Bool {
        switch self { case .anthropic, .customMessages: return true; default: return false }
    }

    static func resolve(_ input: String) -> Self? {
        guard let u = URLComponents(string: input), u.scheme == "https",
              let host = u.host, !host.isEmpty, u.user == nil, u.password == nil,
              u.query == nil, u.fragment == nil, (1...65535).contains(u.port ?? 443),
              !input.contains("\\"), !input.contains("%"), !u.path.contains("//"),
              !u.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              !input.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              u.url?.absoluteString == input else { return nil }
        let base = input.hasSuffix("/") ? String(input.dropLast()) : input
        guard !base.hasSuffix("/models") else { return nil }
        if let preset = allCases.first(where: {
            let suffix = $0.messagesAPI ? "/messages" : "/chat/completions"
            return $0.chat == base || $0.chat == base + suffix
        }) { return preset }
        if base.hasSuffix("/messages") { return .customMessages(String(base.dropLast("/messages".count))) }
        let root = base.hasSuffix("/chat/completions") ? String(base.dropLast("/chat/completions".count)) : base
        return .custom(root)
    }

    var chat: String {
        switch self {
        case .custom(let base): return base + "/chat/completions"
        case .customMessages(let base): return base + "/messages"
        case .anthropic: return "https://api.anthropic.com/v1/messages"
        case .glm: return "https://api.z.ai/api/paas/v4/chat/completions"
        case .qwen: return "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions"
        case .openAI: return "https://api.openai.com/v1/chat/completions"
        case .groq: return "https://api.groq.com/openai/v1/chat/completions"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        case .deepSeek: return "https://api.deepseek.com/chat/completions"
        case .together: return "https://api.together.ai/v1/chat/completions"
        case .openRouter: return "https://openrouter.ai/api/v1/chat/completions"
        case .moonshot: return "https://api.moonshot.ai/v1/chat/completions"
        }
    }
    var list: String {
        switch self {
        case .custom(let base), .customMessages(let base): return base + "/models"
        case .anthropic: return "https://api.anthropic.com/v1/models"
        case .glm, .qwen: return String(chat.dropLast("/chat/completions".count)) + "/models"
        case .openAI: return "https://api.openai.com/v1/models"
        case .groq: return "https://api.groq.com/openai/v1/models"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/models?pageSize=100"
        case .deepSeek: return "https://api.deepseek.com/models"
        case .together: return "https://api.together.ai/v1/models"
        case .openRouter: return "https://openrouter.ai/api/v1/models/user"
        case .moonshot: return "https://api.moonshot.ai/v1/models"
        }
    }
    static func route(_ chatURL: String) -> Self? {
        if chatURL == "https://api.deepseek.com/v1/chat/completions" { return .deepSeek }
        return allCases.first { $0.chat == chatURL }
    }

    func request(key: String) throws -> URLRequest {
        guard !key.isEmpty, key.utf8.count <= 8192,
              key.range(of: #"\A[A-Za-z0-9._~+/-]+=*\z"#, options: .regularExpression) != nil,
              let url = URL(string: list) else { throw ListingFailure.invalidKey }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        r.httpMethod = "GET"
        if self == .gemini { r.setValue(key, forHTTPHeaderField: "x-goog-api-key") }
        else if messagesAPI {
            r.setValue(key, forHTTPHeaderField: "x-api-key")
            r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
        else { r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        return r
    }

    // No free-form labels or messages returned by a remote provider reach UI.
    static func safeID(_ id: String) -> Bool {
        (1...256).contains(id.utf8.count) &&
        id.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_.:/@+-]*\z"#, options: .regularExpression) != nil
    }
    private struct CompatibleList: Decodable {
        struct Entry: Decodable { let id: String; let active: Bool?; let lifecycle: String? }
        let data: [Entry]
        let has_more: Bool?
    }
    private struct GoogleList: Decodable {
        struct Entry: Decodable { let name: String; let supportedGenerationMethods: [String]? }
        let models: [Entry]
        let nextPageToken: String?
    }
    struct Result {
        let ids: [String]
        let partial: Bool
    }
    static let byteLimit = 2_097_152
    static func requireResponse(_ response: URLResponse, for request: URLRequest) throws {
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            throw ListingFailure.redirected
        }
        guard !(300...399).contains(http.statusCode) else { throw ListingFailure.redirected }
        guard http.statusCode == 200 else { throw ListingFailure.rejected(http.statusCode) }
        guard http.mimeType?.lowercased() == "application/json" else { throw ListingFailure.invalidList }
        guard http.expectedContentLength <= Int64(byteLimit) else { throw ListingFailure.oversized }
    }

    func parse(_ data: Data, redacting key: String) throws -> Result {
        guard data.count <= Self.byteLimit else { throw ListingFailure.oversized }
        let candidates: [String]
        var partial = false
        switch self {
        case .gemini:
            let page = try JSONDecoder().decode(GoogleList.self, from: data)
            partial = !(page.nextPageToken ?? "").isEmpty
            candidates = page.models.compactMap {
                guard $0.supportedGenerationMethods?.contains("generateContent") == true,
                      $0.name.hasPrefix("models/") else { return nil }
                return String($0.name.dropFirst(7))
            }
        case .together:
            struct TogetherModel: Decodable { let id: String; let type: String? }
            let entries = try JSONDecoder().decode([TogetherModel].self, from: data)
            candidates = entries.filter { $0.type == "chat" }.map(\.id)
        default:
            let page = try JSONDecoder().decode(CompatibleList.self, from: data)
            partial = page.has_more == true
            candidates = page.data.filter { $0.active != false && $0.lifecycle != "retired" }.map(\.id)
        }
        let valid = Set(candidates.filter { Self.safeID($0) && (key.isEmpty || !$0.contains(key)) }).sorted()
        return Result(ids: Array(valid.prefix(256)), partial: partial || valid.count > 256)
    }

    enum ListingFailure: Error, Equatable {
        case invalidKey, invalidList, rejected(Int), redirected, oversized

        var notice: String {
            switch self {
            case .invalidKey: return "Enter a valid key for this provider. Enter a model ID manually if needed."
            case .invalidList: return "Invalid model list. Your model choice has not changed; enter an exact ID manually."
            case .redirected: return "Model listing redirects are not accepted. Enter an exact model ID manually."
            case .oversized: return "The response exceeds the model-list limit. Enter an exact model ID manually."
            case .rejected(401): return "The provider did not authenticate the key (401). Check it and retry manually."
            case .rejected(403): return "The provider did not authorize model listing (403). Check its permissions or enter a model ID."
            case .rejected(404), .rejected(405): return "The provider did not offer model listing. Enter an exact model ID manually."
            case .rejected(429), .rejected(503): return "Model listing is temporarily unavailable or rate limited. Retry manually or enter a model ID."
            case .rejected(let code): return "Model list unavailable (HTTP \(code)). Your selection was not changed."
            }
        }
    }
}

/// Pure state for one explicit metadata request. Call invalidate before editing
/// the address/key or leaving the form. Late success/error/finally use accepts.
struct ModelLookupEpoch {
    private(set) var current: UUID?
    mutating func begin() -> UUID {
        let id = UUID()
        current = id
        return id
    }
    mutating func invalidate() { current = nil }
    func accepts(_ id: UUID) -> Bool { current == id }
    mutating func finish(_ id: UUID) {
        if accepts(id) { current = nil }
    }
}

/// Restored and picker selections belong to one credential. A manually
/// entered ID may also be entered before the first key on a new form.
struct ProviderModelDraft {
    var id: String
    private var accountID: String?

    init(saved: String? = nil) {
        id = saved ?? ""
        accountID = saved
    }

    mutating func select(_ value: String) {
        id = value
        accountID = value
    }

    mutating func changeKey() {
        if id == accountID { id = "" }
        accountID = nil
    }
}
