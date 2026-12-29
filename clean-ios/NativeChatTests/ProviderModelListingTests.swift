import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OpenMind

final class ProviderModelListingTests: XCTestCase {
    func testKeyReplacementInvalidatesRestoredAndPickedModels() {
        var draft = ProviderModelDraft(saved: "first/stored")
        XCTAssertEqual(draft.id, "first/stored")
        draft.changeKey()
        XCTAssertTrue(draft.id.isEmpty)
        draft.select("second/picked")
        draft.changeKey()
        XCTAssertTrue(draft.id.isEmpty)
        draft.id = "manual"
        draft.changeKey()
        XCTAssertEqual(draft.id, "manual")
    }

    func testFixedURLPairs() throws {
        for service in ProviderModelListing.allCases {
            XCTAssertEqual(ProviderModelListing.route(service.chat), service)
            let request = try service.request(key: "fixture-only")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.url?.absoluteString, service.list)
            XCTAssertEqual(request.url?.host, URL(string: service.chat)?.host)
            XCTAssertFalse(request.url!.absoluteString.contains("fixture-only"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), service == .gemini || service.messagesAPI ? nil : "Bearer fixture-only")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), service == .gemini ? "fixture-only" : nil)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), service.messagesAPI ? "fixture-only" : nil)
            XCTAssertEqual(ProviderModelListing.resolve(service.chat), service)
            for changed in [service.chat + "?x", service.chat + "#", service.chat + "/",
                            service.chat.replacingOccurrences(of: "https://", with: "http://"),
                            service.chat.replacingOccurrences(of: "https://", with: "https://name@")] {
                XCTAssertNil(ProviderModelListing.route(changed))
            }
        }
        XCTAssertNil(ProviderModelListing.route("https://api.openai.com.example/v1/chat/completions"))
        XCTAssertNil(ProviderModelListing.route("https://example.org/v1/chat/completions"))
        for key in ["", "line\nbreak", "key value", String(repeating: "a", count: 8193)] {
            XCTAssertThrowsError(try ProviderModelListing.openAI.request(key: key))
        }
    }

    func testCustomURIAndKeyStayOnTheirOwnProvider() throws {
        let base = "https://models.example:9443/team/v1"
        for suffix in ["", "/", "/chat/completions", "/messages"] {
            let site = try XCTUnwrap(ProviderModelListing.resolve(base + suffix))
            let request = try site.request(key: "per-provider")
            XCTAssertEqual(request.url?.absoluteString, base + "/models")
            XCTAssertEqual(site.chat, base + (suffix == "/messages" ? "/messages" : "/chat/completions"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), suffix == "/messages" ? nil : "Bearer per-provider")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), suffix == "/messages" ? "per-provider" : nil)
        }
        for bad in ["http://example.org", "https://user@example.org", base + "?x", base + "#", base + "/../v1", base + "/%2e", base + "//a", base + "/models"] {
            XCTAssertNil(ProviderModelListing.resolve(bad), bad)
        }
    }

    func testGeminiChatCapableIDsOnlyAndPartialPage() throws {
        let d = Data(#"{"models":[{"name":"models/gem-chat","supportedGenerationMethods":["generateContent"]},{"name":"models/embed","supportedGenerationMethods":["embedContent"]},{"name":"other/wrong","supportedGenerationMethods":["generateContent"]}],"nextPageToken":"unused"}"#.utf8)
        let page = try ProviderModelListing.gemini.parse(d, redacting: "fixture-only")
        XCTAssertEqual(page.ids, ["gem-chat"])
        XCTAssertTrue(page.partial)
    }

    func testDeduplicationFilteringAndBound() throws {
        let d = Data(#"{"data":[{"id":"gpt-b"},{"id":"gpt-a"},{"id":"gpt-a"},{"id":"has space"},{"id":"x-fixture-only"}]}"#.utf8)
        let page = try ProviderModelListing.openAI.parse(d, redacting: "fixture-only")
        XCTAssertEqual(page.ids, ["gpt-a","gpt-b"])
        XCTAssertFalse(page.partial)
        let many = try JSONSerialization.data(withJSONObject: ["data": (0..<300).map { ["id":"chat-\($0)"] }])
        let capped = try ProviderModelListing.openAI.parse(many, redacting: "fixture-only")
        XCTAssertEqual(capped.ids.count, 256)
        XCTAssertTrue(capped.partial)
        XCTAssertThrowsError(try ProviderModelListing.groq.parse(Data(repeating: 0, count: ProviderModelListing.byteLimit + 1), redacting: "test"))
    }

    func testTogetherChatFilter() throws {
        let d = Data(#"[{"type":"chat","id":"org/chat"},{"type":"embedding","id":"embedding/model"}]"#.utf8)
        XCTAssertEqual(try ProviderModelListing.together.parse(d, redacting: "fixture-only").ids, ["org/chat"])
    }

    func testResponseClassificationWithoutNetworking() throws {
        let request = try ProviderModelListing.openAI.request(key: "fixture-only")
        let url = try XCTUnwrap(request.url)
        func response(_ code: Int, at other: URL? = nil, content: String = "application/json",
                      length: Int = 16) -> HTTPURLResponse {
            HTTPURLResponse(url: other ?? url, statusCode: code, httpVersion: "HTTP/1.1",
                            headerFields: ["Content-Type": content, "Content-Length": String(length)])!
        }
        XCTAssertNoThrow(try ProviderModelListing.requireResponse(response(200), for: request))
        func rejects(_ r: HTTPURLResponse, _ reason: ProviderModelListing.ListingFailure) {
            XCTAssertThrowsError(try ProviderModelListing.requireResponse(r, for: request)) { error in
                XCTAssertEqual(error as? ProviderModelListing.ListingFailure, reason)
            }
        }
        for code in [401,403,404,405,429,503] { rejects(response(code), .rejected(code)) }
        rejects(response(301), .redirected)
        rejects(response(200, at: URL(string: "https://example.invalid/v1/models")!), .redirected)
        rejects(response(200, content: "text/html"), .invalidList)
        rejects(response(200, length: ProviderModelListing.byteLimit + 1), .oversized)
        XCTAssertNotEqual(ProviderModelListing.ListingFailure.rejected(401).notice,
                          ProviderModelListing.ListingFailure.rejected(403).notice)
    }

    func testStaleRequestAndCancellationEpoch() {
        var epoch = ModelLookupEpoch()
        let first = epoch.begin()
        XCTAssertTrue(epoch.accepts(first))
        // Configuration/key edit: results and cleanup from the old request are invalid.
        epoch.invalidate()
        XCTAssertFalse(epoch.accepts(first))
        let second = epoch.begin()
        // Even if the address/key were changed back, the original epoch is invalid.
        XCTAssertNotEqual(first, second)
        epoch.finish(first)
        XCTAssertTrue(epoch.accepts(second))
        // Dismissal cancels publication of a still-in-flight response.
        epoch.invalidate()
        XCTAssertFalse(epoch.accepts(second))
        epoch.finish(second)
        XCTAssertNil(epoch.current)
    }
}
