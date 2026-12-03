import Foundation

private final class DiscoveryRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum OMHRuntimeDiscovery {
    enum Failure: String, LocalizedError {
        case address = "Enter an HTTPS runtime address."
        case token = "Enter a discovery token without whitespace."
        case denied = "Runtime rejected the discovery token."
        case response = "Runtime returned an invalid discovery response."
        case unavailable = "Runtime is unavailable or incompatible."
        var errorDescription: String? { rawValue }
    }

    private struct Ready: Decodable { let version: Int; let ready: Bool; let service: String }
    private struct Capabilities: Decodable { let version: Int; let operations: [String] }

    static func check(address: String, token: String,
                      configuration: URLSessionConfiguration = .ephemeral) async throws -> String {
        guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let base = parts.url else { throw Failure.address }
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.token }

        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration, delegate: DiscoveryRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        func get<T: Decodable>(_ operation: String) async throws -> T {
            let url = base.appendingPathComponent("api/v1").appendingPathComponent(operation)
            var request = URLRequest(url: url)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure.response }
            if [401, 403].contains(http.statusCode) { throw Failure.denied }
            guard http.statusCode == 200 else { throw Failure.unavailable }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 16384 else { throw Failure.response }
                data.append(byte)
            }
            guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw Failure.response }
            return value
        }
        let ready: Ready = try await get("ready")
        guard ready.version == 1, ready.ready, ["dashboard", "gateway"].contains(ready.service)
        else { throw Failure.unavailable }
        let caps: Capabilities = try await get("capabilities")
        guard caps.version == 1, ["ready", "capabilities"].allSatisfy(caps.operations.contains)
        else { throw Failure.unavailable }
        return ready.service
    }
}
