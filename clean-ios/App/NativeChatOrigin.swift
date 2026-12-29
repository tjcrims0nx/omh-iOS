import Foundation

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
