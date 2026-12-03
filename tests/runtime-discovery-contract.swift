import Foundation

private final class Gateway: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        precondition(url.host == "runtime.invalid" && request.httpMethod == "GET")
        let status: Int
        let body: String
        if request.value(forHTTPHeaderField: "Authorization") != "Bearer fixture-discovery" {
            status = 401
            body = #"{"error":{"code":"unauthorized"}}"#
        } else {
            status = 200
            switch url.path {
            case "/mount/api/v1/ready", "/missing/api/v1/ready":
                body = #"{"version":1,"service":"gateway","ready":true}"#
            case "/mount/api/v1/capabilities":
                body = #"{"version":1,"operations":["ready","capabilities"]}"#
            case "/missing/api/v1/capabilities":
                body = #"{"version":1,"operations":["ready"]}"#
            default: fatalError("Unexpected route")
            }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
            httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct DiscoveryContract {
    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Gateway.self]
        func check(_ address: String, _ token: String) async throws -> String {
            try await OMHRuntimeDiscovery.check(address: address, token: token, configuration: config)
        }
        let service = try await check("https://runtime.invalid/mount", "fixture-discovery")
        precondition(service == "gateway")
        for (address, token, expected): (String, String, OMHRuntimeDiscovery.Failure) in [
            ("http://runtime.invalid", "fixture-discovery", .address),
            ("https://runtime.invalid/mount", "fixture-provider", .denied),
            ("https://runtime.invalid/missing", "fixture-discovery", .unavailable)
        ] {
            do { _ = try await check(address, token); fatalError("Unexpected success") }
            catch let failure as OMHRuntimeDiscovery.Failure { precondition(failure == expected) }
        }
        print("Runtime discovery contract passed all four cases.")
    }
}
