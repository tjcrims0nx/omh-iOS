import XCTest
@testable import OpenMind

final class StandaloneStartupJournalTests: XCTestCase {
    func testJournalReportsOnlyEventsActuallyRecorded() {
        var journal = StandaloneStartupJournal()
        XCTAssertEqual(journal.fullText, "")
        journal.record(.previewOpened)
        journal.record(.localRuntimeNotBundled)
        journal.record(.noSavedConnection)
        XCTAssertEqual(journal.fullText, """
        [workspace] Native standalone preview opened.
        [workspace] Local runtime and terminal are not bundled.
        [workspace] No saved remote connection.
        """)
        XCTAssertFalse(journal.fullText.contains("authenticated"))
        journal.record(.remoteOpening)
        journal.record(.remoteFailed)
        XCTAssertTrue(journal.fullText.hasSuffix("[workspace] Remote runtime connection failed."))
        XCTAssertFalse(journal.fullText.contains("authenticated"))
        journal.record(.remoteOpening)
        journal.record(.remoteAuthenticated)
        XCTAssertTrue(journal.fullText.hasSuffix("[workspace] Remote runtime authenticated."))
    }

    func testJournalBoundsHistoryAndRecentPreview() {
        var journal = StandaloneStartupJournal()
        journal.record(.previewOpened)
        for _ in 0..<80 { journal.record(.remoteOpening) }
        journal.record(.remoteFailed)
        XCTAssertEqual(journal.events.count, 64)
        XCTAssertEqual(journal.fullText.split(separator: "\n").count, 64)
        XCTAssertEqual(journal.recentText.split(separator: "\n").count, 5)
        XCTAssertFalse(journal.fullText.contains("preview opened."))
        XCTAssertTrue(journal.recentText.hasSuffix("[workspace] Remote runtime connection failed."))
    }
}
