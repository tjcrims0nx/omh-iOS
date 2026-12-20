import Foundation
import XCTest
@testable import OpenMind

final class NativeChatProtocolTests: XCTestCase {
    private let runtime = NativeChatProvider(id: "openai", label: "OpenAI", model: "test", available: true)
    private let named = NativeChatProvider(id: "ios-personal", label: "Custom API", model: "test", available: true)

    func testMatchesPinnedCompanionWireAndKeepsKeysOutsideJSON() throws {
        let attachment = NativeChatAttachment(name: "note.txt", type: "text/plain", contents: Data("fixture".utf8))
        let question = NativeChatMessage(role: .user, text: "Read this", attachments: [attachment])
        let (body, files) = try NativeChatWire.body(for: runtime, history: [question])
        XCTAssertTrue(files)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["provider", "messages"])
        XCTAssertEqual(payload["provider"] as? String, "openai")
        let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["content"] as? String, "Read this")
        let attachments = try XCTUnwrap(messages.first?["attachments"] as? [[String: String]])
        XCTAssertEqual(attachments, [["name": "note.txt", "data": "Zml4dHVyZQ==", "type": "text/plain"]])
        XCTAssertThrowsError(try NativeChatWire.body(for: named, history: [question]))
        let (custom, customFiles) = try NativeChatWire.body(for: named, history: [NativeChatMessage(role: .user, text: "Read this")])
        XCTAssertFalse(customFiles)
        let providerPayload = try XCTUnwrap(try JSONSerialization.jsonObject(with: custom) as? [String: Any])
        XCTAssertEqual(Set(providerPayload.keys), ["model", "messages", "stream"])
        XCTAssertEqual(providerPayload["stream"] as? Bool, false)
    }

    func testHistoryDropsInterruptedRepliesBoundsContextAndKeepsExactPrompt() throws {
        let question = NativeChatMessage(role: .user, text: "Last question")
        let history = [NativeChatMessage(role: .user, text: "Previous question"),
                       NativeChatMessage(role: .assistant, text: "Incomplete", incomplete: true),
                       NativeChatMessage(role: .assistant, text: String(repeating: "🔒", count: 5600)),
                       question]
        let (body, _) = try NativeChatWire.body(for: runtime, history: history)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try XCTUnwrap(payload["messages"] as? [[String: String]])
        XCTAssertEqual(messages.first?["role"], "user")
        XCTAssertEqual(messages.last?["content"], question.text)
        XCTAssertFalse(messages.contains(where: { $0["content"] == "Incomplete" }))
        let context = try XCTUnwrap(messages.first(where: { $0["role"] == "assistant" })?["content"])
        XCTAssertLessThanOrEqual(context.utf16.count, 8000)
        XCTAssertTrue(context.contains("middle omitted"))
        XCTAssertFalse(context.contains("�"))
    }

    func testNDJSONBuffersUTF8AcrossIndividualBytesAndRequiresCompletion() throws {
        let stream = #"{"delta":"first 🔒"}"# + "\n" + #"{"delta":" second"}"# + "\r\n" + #"{"done":true,"model":"m"}"# + "\n"
        var frames = NativeReplyFrames()
        var updates = [NativeReplyFrames.Update]()
        for byte in stream.utf8 {
            if let update = try frames.consume(byte) { updates.append(update) }
        }
        try frames.finish()
        XCTAssertEqual(updates, [.delta("first 🔒"), .delta(" second"), .complete])
        XCTAssertThrowsError(try frames.consume(0))

        var incomplete = NativeReplyFrames()
        for byte in (#"{"delta":"partial"}"# + "\n").utf8 { _ = try incomplete.consume(byte) }
        XCTAssertThrowsError(try incomplete.finish())
        XCTAssertThrowsError(try {
            for byte in (#"{"error":"sensitive internal message","code":"provider-timeout"}"# + "\n").utf8 {
                _ = try incomplete.consume(byte)
            }
        }()) { error in
            XCTAssertEqual(error.localizedDescription, "The provider response timed out.")
        }
    }

    func testProtocolRejectsSpoofedAttachmentsAndUnsafeOrigins() throws {
        XCTAssertThrowsError(try NativeChatWire.attachmentType(name: "../secret.txt", data: Data("data".utf8), isTextFile: true))
        XCTAssertThrowsError(try NativeChatWire.attachmentType(name: "wrong.png", data: Data([0, 8, 9]), isTextFile: false))
        XCTAssertEqual(try NativeChatWire.attachmentType(name: "valid.txt", data: Data("data".utf8), isTextFile: true), "text/plain")
        XCTAssertEqual(try NativeChatWire.attachmentType(name: "valid.pdf", data: Data("%PDF-1.7".utf8), isTextFile: false), "application/pdf")

        let origin = try XCTUnwrap(NativeChatOrigin(URL(string: "https://[::1]:4443/")!))
        XCTAssertEqual(origin.origin, "https://[::1]:4443")
        XCTAssertTrue(origin.accepts(URL(string: "https://[::1]:4443/api/chat")))
        XCTAssertFalse(origin.accepts(URL(string: "https://[::1]:4444/api/chat")))
        XCTAssertFalse(origin.accepts(URL(string: "http://[::1]:4443/api/chat")))
        XCTAssertNil(NativeChatOrigin(URL(string: "https://user:secret@example.com/")!))
        XCTAssertNil(NativeChatOrigin(URL(string: "https://example.com/custom")!))
        let standard = try XCTUnwrap(NativeChatOrigin(URL(string: "https://example.com:443/")!))
        XCTAssertEqual(standard.origin, "https://example.com")
    }
}
