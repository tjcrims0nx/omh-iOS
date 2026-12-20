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

    func testCanonicalNDJSONPreviewUsesOnlyReceivedComponentsAndThenSettles() throws {
        let deltas = [
            "root = Stack([title, body])\n",
            #"title = TextContent("Progress", "large-heavy")"#,
            #"body = Table([Col("Task", ["Bu"#,
            #"ild"])])"#
        ]
        var text = ""
        var parser = NativeReplyFrames()
        for (index, delta) in deltas.enumerated() {
            let chunk = (index == 2 ? "\n" : "") + delta
            let wire = try JSONSerialization.data(withJSONObject: ["delta": chunk]) + Data([10])
            for byte in wire {
                if case .some(.delta(let value)) = try parser.consume(byte) { text += value }
            }
            if index == 0 {
                XCTAssertNil(NativeOpenUICard.progressive(text), "Do not invent a heading from a missing reference.")
            } else if index <= 2 {
                let partial = try XCTUnwrap(NativeOpenUICard.progressive(text))
                XCTAssertEqual(partial.card.blocks, [.line(.init(text: "Progress", style: .heading))])
                XCTAssertNil(NativeOpenUICard.read(text), "A missing or truncated table cannot be settled.")
                XCTAssertEqual(partial.literalTail, index == 2 ? deltas[2] : "")
            } else {
                XCTAssertEqual(NativeOpenUICard.progressive(text)?.card.blocks, [
                    .line(.init(text: "Progress", style: .heading)),
                    .table(.init(headers: ["Task"], rows: [["Build"]]))
                ])
            }
        }
        XCTAssertThrowsError(try parser.finish(), "Showing verified prefix data does not imply reply completion.")
        let done = #"{"done":true,"model":"pinned-fixture"}"# + "\n"
        for byte in done.utf8 { _ = try parser.consume(byte) }
        XCTAssertNoThrow(try parser.finish())
        XCTAssertEqual(NativeOpenUICard.progressive(text)?.card, NativeOpenUICard.read(text))
    }

    func testProgressStopsAtFirstMissingNodeAndTablesAreAtomic() throws {
        let prefix = #"""
        root = Stack([title, body, footer])
        title = Card([CardHeader("Progress")])
        footer = TextContent("Footer")
        body = Table([left, right])
        left = Col("Task", ["Build"])
        """# + "\n"
        let partial = try XCTUnwrap(NativeOpenUICard.progressive(prefix))
        XCTAssertEqual(partial.card.blocks, [.line(.init(text: "Progress", style: .heading))])
        let final = prefix + #"right = Col("Status", ["Ready"])"#
        XCTAssertEqual(NativeOpenUICard.progressive(final)?.card, NativeOpenUICard.read(final))
        XCTAssertEqual(NativeOpenUICard.read(final)?.blocks.count, 3)
        XCTAssertNil(NativeOpenUICard.progressive(prefix + #"right = Col("Status", ["Ready", "Bad"])"#))
    }

    func testTaggedPreviewDoesNotTreatClosedTruncatedOrPlainCodeFencesAsValid() throws {
        let prefix = "root = Stack([title, body])\r\n" + #"title = TextContent("Progress")"# + "\r\n"
        let tagged = "\u{60}\u{60}\u{60}openui\r\n" + prefix
        XCTAssertEqual(NativeOpenUICard.progressive(tagged)?.card.lines.map(\.text), ["Progress"])
        XCTAssertEqual(NativeOpenUICard.progressive(tagged + "\u{60}")?.literalTail, "\u{60}")
        XCTAssertNil(NativeOpenUICard.progressive(tagged + "\u{60}\u{60}\u{60}"))
        XCTAssertNil(NativeOpenUICard.progressive("\u{60}\u{60}\u{60}swift\n" + prefix))
        XCTAssertNil(NativeOpenUICard.progressive(prefix.replacingOccurrences(of: "\r\n", with: "\u{2028}")))
    }

    func testInvalidOrUnsupportedStreamingTailImmediatelyFallsBackToLiteral() throws {
        let title = #"root = Stack([title, body])"# + "\n" + #"title = TextContent("Progress")"# + "\n"
        XCTAssertNotNil(NativeOpenUICard.progressive(title))
        for suffix in [
            #"body = Button("Run", @ToAssistant("run"))"#,
            #"body = Form("#,
            #"body = Stack([title]) not-openui"#,
            #"body = TextContent("x", 45)"#,
            "body = root",
            "title = TextContent(\"Duplicate\")",
            "unused = TextContent(\"Not part of the root\")",
            String(repeating: " ", count: 16_384)
        ] {
            XCTAssertNil(NativeOpenUICard.progressive(title + suffix), suffix.prefix(80).description)
        }
        let invalidLater = title + #"body = Card([missing])"# + "\n" + "missing = body"
        XCTAssertNil(NativeOpenUICard.progressive(invalidLater), "Reject reference cycles rather than presenting a valid result.")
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
