import XCTest
@testable import OpenMind

final class NativeOpenUICardTests: XCTestCase {
    func testReadsDocumentedStackTextAndCardHeaderAsData() throws {
        let source = #"""
        root = Stack([card, caption])
        card = Card([CardHeader("Order 42", "Yesterday"), headline])
        headline = TextContent("Three items\nReady", "large-heavy")
        caption = TextContent("Data only")
        """#
        let result = try XCTUnwrap(NativeOpenUICard.read(source))
        XCTAssertEqual(result.lines.map(\.text), ["Order 42", "Yesterday", "Three items\nReady", "Data only"])
        XCTAssertEqual(result.lines.map(\.style), [.heading, .caption, .heading, .body])
    }

    func testExactPinnedHarnessCanonicalPromptExampleIsNativeData() throws {
        // tjcrims0nx/openmind-harness@0f664894 frontend-next/scripts/copy-assets.mjs
        let canonical = #"""
        root = Stack([title, body])
        title = TextContent("Progress", "large-heavy")
        body = Table([Col("Task", ["Build"])])
        """#
        let card = try XCTUnwrap(NativeOpenUICard.read(canonical))
        XCTAssertEqual(card.blocks, [
            .line(.init(text: "Progress", style: .heading)),
            .table(.init(headers: ["Task"], rows: [["Build"]]))
        ])
    }

    func testUnsupportedActionsAndBrokenProgramsFallBackToLiteralText() {
        for source in [
            #"root = Stack([Button("Do it", @ToAssistant("do it"))])"#,
            #"root = Stack([TextContent("Safe"), Form("f", actions)])"#,
            #"root = Stack([TextContent("Plain")], "row")"#,
            #"root = Stack([Table([Col("a",["x"]),Col("b",["y","z"])])])"#,
            "root = Stack([later])\nlater = Card([root])",
            "root = Stack([missing])",
            #"root = Stack([TextContent("Shown")]); extra()"#,
            "Ordinary Markdown\n# Title"
        ] {
            XCTAssertNil(NativeOpenUICard.read(source), source)
        }
    }
}
