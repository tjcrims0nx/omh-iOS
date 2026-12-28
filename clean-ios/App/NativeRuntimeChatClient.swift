import Foundation

private final class NativeChatSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct NativeChatOrigin: Sendable {
    let root: URL
    let origin: String
    private let host: String
    private let port: Int

    init?(_ url: URL) {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              (components.path.isEmpty || components.path == "/"),
              (1...65_535).contains(components.port ?? 443),
              !url.absoluteString.contains("\\") else { return nil }
        self.host = host.lowercased()
        port = components.port ?? 443
        components.scheme = "https"
        if port == 443 { components.port = nil }
        components.path = ""
        guard let root = components.url else { return nil }
        self.root = root
        origin = root.absoluteString
    }

    func accepts(_ response: URL?) -> Bool {
        guard let response, let components = URLComponents(url: response, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme?.lowercased() == "https" && components.host?.lowercased() == host &&
            (components.port ?? 443) == port && components.user == nil && components.password == nil
    }
}

// Immutable endpoints and isolated URLSession instances; URLSession is thread-safe.
final class NativeRuntimeChatClient: @unchecked Sendable {
    private struct Catalog: Decodable { let providers: [NativeChatProvider] }
    private struct Session: Decodable { let csrf: String }
    private struct PlainReply: Decodable { let text: String }
    private struct PersonalReply: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
        }
        let choices: [Choice]
    }

    private let origin: NativeChatOrigin?
    private let authorization: String?
    private let catalogSession: URLSession
    private let runtimeSession: URLSession
    private let customSession: URLSession

    init(runtimeURL: URL, runtimeToken: String) {
        origin = NativeChatOrigin(runtimeURL)
        authorization = runtimeToken.range(of: #"^[A-Za-z0-9_-]{32,128}$"#, options: .regularExpression) == nil ? nil :
            "Basic " + Data(("omh:" + runtimeToken).utf8).base64EncodedString()
        // Startup uses one short, independently bounded metadata transaction.
        // Do not reuse the long streaming deadline for the connection screen.
        catalogSession = Self.session(request: 22, resource: 28)
        runtimeSession = Self.session(request: 185, resource: 190)
        customSession = Self.session(request: 30, resource: 60)
    }

    deinit { invalidate() }

    func invalidate() {
        catalogSession.invalidateAndCancel()
        runtimeSession.invalidateAndCancel()
        customSession.invalidateAndCancel()
    }

    private static func session(request: TimeInterval, resource: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = request
        configuration.timeoutIntervalForResource = resource
        return URLSession(configuration: configuration, delegate: NativeChatSessionDelegate(), delegateQueue: nil)
    }

    private func request(path: String, body: Data? = nil, csrf: String? = nil, attachments: Bool = false) throws -> URLRequest {
        guard let origin, let authorization, let url = URL(string: origin.origin + path), origin.accepts(url) else {
            throw NativeChatFailure.invalidRuntime
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        if let body, let csrf {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue(origin.origin, forHTTPHeaderField: "Origin")
            request.setValue(csrf, forHTTPHeaderField: "X-OMH-CSRF")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
            if attachments { request.setValue("1", forHTTPHeaderField: "X-OMH-Attachments") }
        }
        return request
    }

    private func validateRuntime(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let response = response as? HTTPURLResponse, origin?.accepts(response.url) == true else {
            throw NativeChatFailure.malformed
        }
        guard response.statusCode != 401, response.statusCode != 403 else { throw NativeChatFailure.unauthorized }
        guard (200...299).contains(response.statusCode) else { throw NativeChatFailure.runtimeHTTP(response.statusCode) }
        return response
    }

    private static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < limit else { throw NativeChatFailure.oversized }
            data.append(byte)
        }
        return data
    }

    private func json<T: Decodable>(_ type: T.Type, _ request: URLRequest, size: Int,
                                    over session: URLSession) async throws -> T {
        let (bytes, response) = try await session.bytes(for: request)
        let http = try validateRuntime(response)
        guard http.mimeType?.lowercased() == "application/json" else { throw NativeChatFailure.malformed }
        let data = try await Self.collect(bytes, limit: size)
        guard let decoded = try? JSONDecoder().decode(type, from: data) else { throw NativeChatFailure.malformed }
        return decoded
    }

    func providers() async throws -> [NativeChatProvider] {
        var metadata = try request(path: "/api/chat")
        metadata.timeoutInterval = 22
        let response = try await json(Catalog.self, metadata, size: 65_536, over: catalogSession)
        let remote = response.providers
        guard remote.count <= 64, Set(remote.map(\.id)).count == remote.count,
              remote.allSatisfy({ provider in
                  provider.id.range(of: #"^[a-z][a-z0-9-]{0,63}$"#, options: .regularExpression) != nil &&
                  !provider.label.isEmpty && provider.label.utf8.count <= 256 && provider.model.utf8.count <= 256 &&
                  !provider.label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) &&
                  !provider.model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
              }) else { throw NativeChatFailure.malformed }
        // A runtime cannot impersonate the user's local Keychain provider.
        return remote.filter { $0.id != NativeChatProvider.personalID }
    }

    @MainActor
    func streamRuntime(body: Data, attachments: Bool, update: (String) -> Void) async throws {
        let session = try await json(Session.self, request(path: "/api/session"), size: 4096, over: runtimeSession)
        guard session.csrf.range(of: #"^[A-Za-z0-9_-]{16,128}$"#, options: .regularExpression) != nil else {
            throw NativeChatFailure.malformed
        }
        let request = try request(path: "/api/chat", body: body, csrf: session.csrf, attachments: attachments)
        let (bytes, response) = try await runtimeSession.bytes(for: request)
        let http = try validateRuntime(response)
        switch http.mimeType?.lowercased() {
        case "application/x-ndjson":
            var frames = NativeReplyFrames()
            for try await byte in bytes {
                try Task.checkCancellation()
                switch try frames.consume(byte) {
                case .some(.delta(let text)): if !text.isEmpty { update(text) }
                case .some(.complete): return
                case nil: break
                }
            }
            try frames.finish()
        case "application/json":
            // Some compatible companion/proxy versions legitimately return a single JSON message.
            let data = try await Self.collect(bytes, limit: 524_288)
            guard let reply = try? JSONDecoder().decode(PlainReply.self, from: data),
                  Self.validReply(reply.text) else { throw NativeChatFailure.malformed }
            update(reply.text)
        default:
            throw NativeChatFailure.malformed
        }
    }

    /// Explicitly initiated by the personal-provider form, never at launch or Send.
    static func discoverModels(_ service: ProviderModelListing, key: String) async throws -> ProviderModelListing.Result {
        let request = try service.request(key: key)
        let lookup = session(request: 10, resource: 15)
        defer { lookup.invalidateAndCancel() }
        let (bytes, response) = try await lookup.bytes(for: request)
        try ProviderModelListing.requireResponse(response, for: request)
        let data: Data
        do { data = try await collect(bytes, limit: ProviderModelListing.byteLimit) }
        catch NativeChatFailure.oversized { throw ProviderModelListing.ListingFailure.oversized }
        try Task.checkCancellation()
        return try service.parse(data, redacting: key)
    }

    private static func validReply(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf16.count <= NativeChatWire.maxReplyLength
    }

    func sendCustom(body: Data, provider: PersonalProvider) async throws -> String {
        // The two sessions never share header credentials or a destination.
        var request = URLRequest(url: provider.endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        let messagesAPI = provider.endpoint.path.hasSuffix("/messages")
        if messagesAPI {
            guard var payload = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                throw NativeChatFailure.badRequest
            }
            payload["max_tokens"] = 1024
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            request.setValue(provider.bearer, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.httpBody = body
            request.setValue("Bearer " + provider.bearer, forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await customSession.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.url == provider.endpoint else {
            throw NativeChatFailure.malformed
        }
        guard (200...299).contains(response.statusCode) else { throw NativeChatFailure.providerHTTP(response.statusCode) }
        guard response.mimeType?.lowercased() == "application/json" else { throw NativeChatFailure.malformed }
        let data = try await Self.collect(bytes, limit: 524_288)
        if messagesAPI {
            struct Reply: Decodable {
                struct Part: Decodable { let type: String; let text: String? }
                let content: [Part]
            }
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw NativeChatFailure.malformed }
            let text = reply.content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
            guard Self.validReply(text) else { throw NativeChatFailure.malformed }
            return text
        }
        guard let reply = try? JSONDecoder().decode(PersonalReply.self, from: data),
              let text = reply.choices.first?.message.content, Self.validReply(text) else { throw NativeChatFailure.malformed }
        return text
    }
}
