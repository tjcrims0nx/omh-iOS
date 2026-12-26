import UIKit
import XCTest
@testable import OpenMind

@MainActor
final class NativeReplyClipboardTests: XCTestCase {
    func testCopyWritesOnlyExactCompletedAssistantText() throws {
        // Exercise UIKit's real pasteboard without reading or modifying the system clipboard.
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        board.string = "unchanged sentinel"
        let user = NativeChatMessage(role: .user, text: "User message")
        let empty = NativeChatMessage(role: .assistant, text: "")
        let whitespace = NativeChatMessage(role: .assistant, text: " \t\n")
        let incomplete = NativeChatMessage(role: .assistant, text: "Partial reply", incomplete: true)
        for entry in [user, empty, whitespace, incomplete] {
            XCTAssertFalse(NativeReplyClipboard.canCopy(entry))
            XCTAssertFalse(NativeReplyClipboard.copy(entry, into: board))
            XCTAssertEqual(board.string, "unchanged sentinel")
        }
        let exact = "  Markdown: **bold** and Unicode: é 🟣\n\n```swift\nlet x = 7\n```\n"
        let attachment = NativeChatAttachment(name: "not-clipboard.txt", type: "text/plain",
                                              contents: Data("not-in-the-clipboard".utf8))
        let reply = NativeChatMessage(role: .assistant, text: exact, attachments: [attachment])
        XCTAssertTrue(NativeReplyClipboard.canCopy(reply))
        XCTAssertTrue(NativeReplyClipboard.copy(reply, into: board))
        let copied = try XCTUnwrap(board.string)
        XCTAssertEqual(Array(copied.utf8), Array(exact.utf8))
        XCTAssertEqual(board.numberOfItems, 1)
        XCTAssertEqual(reply.text, exact, "Copy must not mutate the response")
    }
}
