import XCTest
@testable import OpenMind

final class WorkspaceSessionTests: XCTestCase {
    func testFavoritesAndRecentCannotExpandNewCatalog() {
        var order = ModelOrder()
        let custom = NativeChatProvider.personalID
        let id = ModelOrder.Item(provider: custom, model: "shared")
        let remote = ModelOrder.Item(provider: "other", model: "shared")
        order.toggle(id)
        order.selected(.init(provider: custom, model: "recent"))
        order.selected(.init(provider: custom, model: "old"))
        XCTAssertEqual(order.ordered(["a", "recent", "shared"]) { .init(provider: custom, model: $0) },
                       ["shared", "recent", "a"])
        XCTAssertFalse(order.favorites.contains(remote))
        order.selected(remote)
        order.forgetPersonal()
        XCTAssertTrue(order.favorites.isEmpty)
        XCTAssertEqual(order.recent, [remote])
        XCTAssertEqual(order.ordered(["a", "shared"]) { .init(provider: custom, model: $0) }, ["a", "shared"])
    }

    func testRecentsUniqueBoundedAndFavoriteReversible() {
        var order = ModelOrder()
        for index in 0..<10 { order.selected(.init(provider: "local", model: String(index))) }
        let item = ModelOrder.Item(provider: "local", model: "7")
        order.selected(item)
        XCTAssertEqual(order.recent.map(\.model), ["7","9","8","6","5"])
        order.toggle(item)
        order.toggle(item)
        XCTAssertTrue(order.favorites.isEmpty)
    }

    func testHistorySearchPinRestoreAndRemove() {
        var shelf = ChatShelf()
        let first = shelf.current
        let prompt = NativeChatMessage(role: .user, text: "Draft")
        XCTAssertTrue(shelf.keep([prompt]))
        XCTAssertTrue(shelf.keep([prompt, .init(role: .assistant, text: "The answer")]))
        shelf.togglePin(first)
        shelf.start()
        XCTAssertTrue(shelf.keep([.init(role: .user, text: "Later")]))
        XCTAssertEqual(shelf.matching("").first?.id, first)
        XCTAssertEqual(shelf.matching("ANSWER").map(\.id), [first])
        XCTAssertEqual(shelf.open(first)?.first?.id, prompt.id)
        shelf.remove(first)
        XCTAssertNil(shelf.open(first))
    }

    func testHistoryDoesNotArchiveFilesOrEvictPins() {
        var shelf = ChatShelf()
        let file = NativeChatAttachment(name: "a", type: "text/plain", contents: Data([1]))
        XCTAssertFalse(shelf.keep([.init(role: .user, text: "look", attachments: [file])]))
        for _ in 0..<12 {
            XCTAssertTrue(shelf.keep([.init(role: .user, text: "Keep")]))
            let id = shelf.current
            shelf.togglePin(id)
            shelf.start()
        }
        XCTAssertFalse(shelf.keep([.init(role: .user, text: "Overflow")]))
        XCTAssertEqual(shelf.chats.count, 12)
    }

    func testEditAsDraftDoesNotReplaceTextOrReuseAssistantResponses() {
        let prompt = NativeChatMessage(role: .user, text: "Original")
        XCTAssertEqual(ChatShelf.editable(prompt, draft: ""), "Original")
        XCTAssertNil(ChatShelf.editable(prompt, draft: "New text"))
        XCTAssertNil(ChatShelf.editable(.init(role: .assistant, text: "Answer"), draft: ""))
    }

    func testActivityNeverKeepsUnrecognizedToolStrings() {
        var log = BridgeActivity()
        log.record(.denied, tool: "omjb_status")
        XCTAssertEqual(log.entries.first?.tool, "omjb_status")
        for _ in 0..<40 { log.record(.failed, tool: "untrusted diagnostic") }
        XCTAssertEqual(log.entries.count, 30)
        XCTAssertTrue(log.entries.allSatisfy { $0.tool == nil })
    }
}
