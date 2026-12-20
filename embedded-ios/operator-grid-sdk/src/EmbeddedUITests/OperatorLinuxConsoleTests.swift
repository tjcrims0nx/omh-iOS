import XCTest
import UIKit

@MainActor
final class OperatorLinuxConsoleTests: XCTestCase {
    private lazy var app = XCUIApplication()
    private var start: XCUIElement { app.buttons["operator-start"] }
    private var command: XCUIElement { app.textFields["operator-command"] }
    private var transcript: XCUIElement { app.staticTexts["operator-transcript"] }
    private func finish() {
        XCUIDevice.shared.orientation = .portrait
        app.terminate()
    }
    private func awaitCondition(_ timeout: TimeInterval, _ condition: () -> Bool) {
        let end = ProcessInfo.processInfo.systemUptime + timeout
        while !condition() && ProcessInfo.processInfo.systemUptime < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(condition())
    }
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "OperatorTerminal-" + name; attachment.lifetime = .keepAlways
        add(attachment)
    }
    // Exercise the real light-mode rendering rather than inspect a Swift color constant.
    private func verifyVisibleLightOutput() {
        let window = app.scrollViews["operator-transcript-window"]
        reveal(window)
        let captured = window.screenshot()
        guard let cg = captured.image.cgImage, cg.width >= 100, cg.height >= 40 else {
            XCTFail("Missing real visible transcript viewport"); return
        }
        let width = min(cg.width, 1024)
        let height = min(cg.height, 600)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drew = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height,
                             bitsPerComponent: 8, bytesPerRow: width*4,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))); return true
        }
        XCTAssertTrue(drew); guard drew else { return }
        var lightInk = 0, darkBackground = 0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let r = Int(bytes[i]), g = Int(bytes[i+1]), b = Int(bytes[i+2])
            #if OMH_NATIVE_TERMINAL_GRID
            // NativeChatPalette.primary is very pale lavender, not terminal green.
            if r > 170 && g > 165 && b > 175 && abs(r-g) <= 22 && abs(b-g) <= 30 { lightInk += 1 }
            #else
            if r > 128 && g >= r + 16 && g >= b + 10 && b > r { lightInk += 1 }
            #endif
            if max(r, max(g,b)) < 32 { darkBackground += 1 }
        }
        #if OMH_NATIVE_TERMINAL_GRID
        XCTAssertGreaterThan(lightInk, 40, "OMH primary text must be visibly rendered in the native grid")
        #else
        XCTAssertGreaterThan(lightInk, 40, "Actual light-appearance pixels must resolve as light mint ink, not black-on-black, a system border or white page text")
        #endif
        XCTAssertGreaterThan(darkBackground, width*height/4, "Actual output viewport must remain predominantly dark")
        let crop = XCTAttachment(screenshot: captured); crop.name = "OperatorTerminal-08-readable-light-transcript"
        crop.lifetime = .keepAlways; add(crop)
    }
    private func see(_ s: String, _ timeout: TimeInterval = 45) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@",s), object: transcript)
        XCTAssertEqual(XCTWaiter.wait(for: [e], timeout: timeout), .completed, "Missing guest output: " + s)
    }
    private func reveal(_ element: XCUIElement) {
        for i in 0..<12 where !element.isHittable {
            let frame = element.frame
            if element.exists && !frame.isEmpty {
                if frame.midY < app.frame.midY { app.swipeDown() } else { app.swipeUp() }
            } else if i < 6 { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 8)); XCTAssertTrue(element.isHittable)
    }
    private func line(_ text: String) {
        reveal(command); command.tap(); command.typeText(text+"\n")
    }
    private func enterSettings(allowance: TimeInterval = 720) {
        continueAfterFailure = false
        executionTimeAllowance = allowance
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        XCTAssertTrue(app.textViews["native-chat-composer"].waitForExistence(timeout: 200))
        XCTAssertFalse(command.exists)
        let runtime = app.buttons["native-chat-connection"]
        if !runtime.isHittable { app.buttons["native-chat-navigation"].tap() }
        XCTAssertTrue(runtime.waitForExistence(timeout: 10)); runtime.tap()
        XCTAssertTrue(app.navigationBars["On-device Harness"].waitForExistence(timeout: 12))
    }
    private func enterConsole(allowance: TimeInterval = 720) {
        enterSettings(allowance: allowance)
        openTerminal()
    }
    private func openTerminal() {
        let link = app.buttons["operator-open"]; reveal(link); link.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 10)); XCTAssertFalse(command.exists)
    }
    @discardableResult
    private func login() -> TimeInterval {
        reveal(start)
        let tappedAt = ProcessInfo.processInfo.systemUptime
        start.tap(); see("buildroot login:", 100); line("root"); see("# ")
        return tappedAt
    }
    private func audit() throws {
        guard #available(iOS 17.0, *) else { XCTFail("Actual Apple accessibility audit required"); return }
        try app.performAccessibilityAudit(for: [.textClipped, .sufficientElementDescription, .dynamicType])
    }
    func testOperatorOnlyLinuxShellInApp() throws {
        defer { finish() }; enterConsole(); shot("01-opt-in"); login()
        line("echo plain-result=$((131*37))"); see("plain-result=4847")
        line("echo typed >/tmp/omh-note; echo bytes=$(cat /tmp/omh-note | wc -c)"); see("bytes=6")
        line("test ! -e /opt/omh/mobile-runtime.mjs && echo separate-$((22+17))"); see("separate-39")
        shot("02-real-shell"); verifyVisibleLightOutput()
        let end = app.buttons["operator-end"]; reveal(end); end.tap()
        XCTAssertFalse(command.exists); XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertFalse(transcript.label.contains("plain-result=4847"))
        login()
        line("test ! -e /tmp/omh-note && echo fresh-$((13+4))"); see("fresh-17")
        shot("03-fresh-session")
        reveal(end); end.tap()
        try audit()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.textViews["native-chat-composer"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.webViews.firstMatch.exists)
    }
    #if OMH_NATIVE_TERMINAL_GRID
    func testNativeTerminalGridRendersAndRestoresRealAlternateScreen() throws {
        defer { finish() }
        enterConsole()
        login()
        line("printf '%s%s\\n' PRIMARY_GRID_ BEFORE")
        see("PRIMARY_GRID_BEFORE")
        // The evaluated strings are not contiguous in the echoed command. These
        // assertions therefore require actual output and screen edits from BusyBox.
        let draw = "printf '\\033[?1049h\\033[2J\\033[H%s%s\\033[2;4H%s%s\\033[1;1H\\033[2K%s%s' PREVIOUS_ ERASED POSITIONED_ CELL REPLACEMENT_ ROW; read _; printf '\\033[?1049l%s%s\\n' PRIMARY_GRID_ RESTORED"
        line(draw)
        see("REPLACEMENT_ROW")
        see("POSITIONED_CELL")
        let mode = app.descendants(matching: .any)["operator-grid-screen"]
        XCTAssertTrue(mode.waitForExistence(timeout: 8))
        XCTAssertTrue(mode.label.contains("Alternate screen"))
        XCTAssertFalse(transcript.label.contains("PREVIOUS_ERASED"))
        XCTAssertFalse(transcript.label.contains("PRIMARY_GRID_BEFORE"))
        XCTAssertTrue(transcript.label.contains("\n   POSITIONED_CELL"),
                      "CUP at row 2, column 4 must shift cells on the grid, not append to a log")
        XCTAssertFalse(app.webViews.firstMatch.exists)
        reveal(app.scrollViews["operator-transcript-window"])
        shot("14-native-grid-alternate")

        line("return")
        see("PRIMARY_GRID_RESTORED")
        see("PRIMARY_GRID_BEFORE")
        XCTAssertTrue(mode.label.contains("Primary screen"))
        XCTAssertFalse(transcript.label.contains("POSITIONED_CELL"))
        reveal(app.scrollViews["operator-transcript-window"])
        shot("15-native-grid-primary")
        verifyVisibleLightOutput()

        XCUIDevice.shared.orientation = .landscapeLeft
        awaitCondition(12) { app.frame.width > app.frame.height }
        line("echo GRID_$((43*17))"); see("GRID_731")
        line("printf '\\342\\224\\200%s%s\\n' GRID_ BOX")
        see("─GRID_BOX")
        reveal(app.scrollViews["operator-transcript-window"])
        shot("16-native-grid-box-stroke")
        let end = app.buttons["operator-end"]; reveal(end); end.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertFalse(transcript.label.contains("GRID_731"))
    }
    #endif

    #if OMH_TERN_THEME_SPIKE
    func testTernNativeTerminalThemeStillRunsTheBundledGuest() throws {
        defer { finish() }
        enterConsole()
        let heading = app.descendants(matching: .any)["operator-tern-title"]
        reveal(heading)
        XCTAssertTrue(heading.label.contains("Linux serial console"))
        login()
        line("echo tern-local-result=$((29*23))"); see("tern-local-result=667")
        verifyVisibleLightOutput()
        XCTAssertFalse(app.webViews.firstMatch.exists)
        shot("tern-local-native-console")
        let end = app.buttons["operator-end"]; reveal(end); end.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertFalse(transcript.label.contains("tern-local-result=667"))
    }
    #endif

    func testForegroundControlsRotationAndBackgroundDiscard() throws {
        defer { finish() }; enterConsole(); login()
        line("sh -c 'echo sleeping-$((10*7)); sleep 90'"); see("sleeping-70")
        let interrupt = app.buttons["Interrupt foreground command"]
        let eof = app.buttons["Send end of input"]
        reveal(interrupt); interrupt.tap()
        line("echo resumed-$((12+8))"); see("resumed-20", 20)
        line("echo waiting-$((15+9)); read v; echo eof-$((95*2))"); see("waiting-24")
        reveal(eof); eof.tap(); see("eof-190", 20)
        line("echo volatile >/tmp/omh-active; echo marked-$((7*7))"); see("marked-49")
        XCUIDevice.shared.orientation = .landscapeLeft
        awaitCondition(12) { app.frame.width > app.frame.height }
        line("cat /tmp/omh-active; echo rotated-$((6+7))"); see("rotated-13")
        shot("04-landscape-controls")
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.press(.home)
        awaitCondition(12) {
            let state = app.state
            return state == .runningBackground || state == .runningBackgroundSuspended
        }
        app.activate()
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        XCTAssertFalse(command.exists)
        XCTAssertEqual(app.staticTexts["operator-status"].label,"Backgrounded. Guest memory discarded.")
        XCTAssertFalse(transcript.label.contains("marked-49")); shot("05-background-discard")
        login()
        line("test ! -e /tmp/omh-active && echo discarded-$((3*3))"); see("discarded-9")
        reveal(app.buttons["operator-end"]); app.buttons["operator-end"].tap()
    }
    // Run separately with the simulator's actual largest content-size setting.
    func testLargestDynamicTypeAllowsRealConsoleControls() throws {
        defer { finish() }; enterConsole(); try audit(); login()
        line("echo large-text-$((2*7))"); see("large-text-14")
        for e in [command,app.buttons["operator-send"],app.buttons["Interrupt foreground command"],
                  app.buttons["Send end of input"],app.buttons["operator-end"]] {
            reveal(e)
            XCTAssertGreaterThanOrEqual(e.frame.width, 44)
            XCTAssertGreaterThanOrEqual(e.frame.height, 44)
        }
        shot("06-largest-type-controls"); try audit()
        app.buttons["operator-end"].tap()
    }
    private func trustedRead() {
        let review = app.buttons["embedded-review-workspace"]
        reveal(review); review.tap()
        let permit = app.alerts["Allow a read-only workspace check?"]
        XCTAssertTrue(permit.waitForExistence(timeout: 12))
        permit.buttons["Deny"].tap()
        let result = app.staticTexts["embedded-workspace-result"]
        XCTAssertTrue(result.wait(for: \.label, toEqual: "Denied. No task submitted.", timeout: 12))
        reveal(review); review.tap()
        XCTAssertTrue(permit.waitForExistence(timeout: 12))
        permit.buttons["Allow once"].tap()
        // Refuse a stale success label from an earlier request.
        XCTAssertTrue(result.wait(for: \.label, toEqual: "OpenMind Harness local workspace verified.", timeout: 75))
    }
    private struct ReviewedRows {
        let options: Set<String>
        let stored: Set<String>
    }
    private func openHistory() {
        let button = app.buttons["embedded-open-history"]
        reveal(button); button.tap()
        XCTAssertTrue(app.navigationBars["Workspace history"].waitForExistence(timeout: 12))
    }
    private func closeHistory() {
        let button = app.buttons["Close history"]; reveal(button); button.tap()
        XCTAssertTrue(app.navigationBars["Workspace history"].waitForNonExistence(timeout: 12))
        XCTAssertTrue(app.navigationBars["On-device Harness"].exists)
    }
    private func reviewedRows() -> ReviewedRows {
        let review = app.buttons["embedded-review-history"]; reveal(review); review.tap()
        // This section exists only after the asynchronous review completed.
        let noNew = app.staticTexts["No new receipts found."]
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "embedded-history-select-"))
        awaitCondition(30) { choices.firstMatch.exists || noNew.exists }
        let list = choices.allElementsBoundByIndex.map { String($0.identifier.dropFirst("embedded-history-select-".count)) }
        for id in list { XCTAssertEqual(UUID(uuidString: id)?.uuidString.lowercased(), id) }
        XCTAssertEqual(Set(list).count, list.count)
        let saved = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "embedded-history-saved-"))
        let savedIDs = Set(saved.allElementsBoundByIndex.map { String($0.identifier.dropFirst("embedded-history-saved-".count)) })
        return ReviewedRows(options: Set(list), stored: savedIDs)
    }
    private func save(_ id: String) -> String {
        let candidate = app.buttons["embedded-history-select-" + id]; reveal(candidate); candidate.tap()
        let commit = app.buttons["embedded-save-history"]; reveal(commit); commit.tap()
        let row = app.descendants(matching: .any).matching(identifier: "embedded-history-saved-" + id).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30)); XCTAssertTrue(row.label.contains(id))
        XCTAssertTrue(row.label.lowercased().contains("image c234f3479dc2"))
        return row.label
    }
    // Run ONLY in the separate first-launch lane on a newly created device.
    // This proves no external Harness service is required; a Wi-Fi icon is not
    // evidence that the host had no Internet access.
    func testFreshBundledHarnessAndTerminalWithoutExternalRuntime() {
        defer { finish() }
        app.launchArguments = ["-runtimeAddress", "https://not-a-harness.invalid"]
        enterSettings(allowance: 720)
        XCTAssertTrue(app.staticTexts["No external Harness host is required."].exists)
        XCTAssertTrue(app.staticTexts["0f6648944df1"].exists)
        openHistory(); let empty = reviewedRows()
        XCTAssertTrue(empty.options.isEmpty && empty.stored.isEmpty, "First launch requires a truly empty guest and receipt index")
        closeHistory()
        trustedRead()
        openHistory(); let before = reviewedRows()
        guard before.options.count == 1, let firstID = before.options.first else { XCTFail("First real read did not produce exactly one task"); return }
        XCTAssertTrue(before.stored.isEmpty); closeHistory()
        shot("12-first-install-local-workspace")
        openTerminal(); login()
        line("echo local-shell-$((74*19))"); see("local-shell-1406", 25)
        shot("13-first-install-local-shell")
        let end = app.buttons["operator-end"]; reveal(end); end.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 12)); XCTAssertFalse(command.exists)
        app.navigationBars["Operator terminal"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["On-device Harness"].waitForExistence(timeout: 12))
        trustedRead()
        openHistory(); let after = reviewedRows()
        XCTAssertTrue(after.options.contains(firstID))
        XCTAssertEqual(after.options.count, 2)
        XCTAssertTrue(after.stored.isEmpty); closeHistory()
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertFalse(app.webViews.firstMatch.exists)
    }
    // This is real elapsed time in the release app, not a shortened test timer.
    func testActualTenMinuteWatchdogDisposesRunningGuest() {
        defer { finish() }; enterSettings(allowance: 1080)
        openHistory(); let initial = reviewedRows(); closeHistory()
        trustedRead()
        openHistory(); let first = reviewedRows()
        let newIDs = first.options.subtracting(initial.options)
        guard newIDs.count == 1, let firstID = newIDs.first else { XCTFail("Expected exactly one newly approved receipt"); return }
        XCTAssertTrue(first.options.isSuperset(of: initial.options))
        XCTAssertEqual(first.stored, initial.stored)
        let originalReceipt = save(firstID)
        shot("09-before-timeout-saved-receipt"); closeHistory()
        openTerminal(); let tappedAt = login(); line("echo timed-$((6*9))"); see("timed-54")
        let status = app.staticTexts["operator-status"]
        let ended = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@", "Ten-minute session limit reached. Guest memory discarded."),object:status)
        XCTAssertEqual(XCTWaiter.wait(for:[ended],timeout:625),.completed)
        XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - tappedAt, 600, "A shortened timer must not pass the ten-minute watchdog check")
        XCTAssertTrue(start.exists); XCTAssertFalse(command.exists); XCTAssertFalse(transcript.label.contains("timed-54"))
        shot("07-elapsed-limit")
        // Do not launch, activate, reconnect, stop or restart the app or guest.
        // Closing the operator detail must return to its original settings sheet.
        XCTAssertEqual(app.state, .runningForeground)
        let nav = app.navigationBars["Operator terminal"]; XCTAssertTrue(nav.exists)
        nav.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["On-device Harness"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["embedded-start"].exists)
        XCTAssertFalse(app.buttons["Connect runtime"].exists)
        trustedRead(); shot("10-after-timeout-authenticated-read")
        openHistory()
        // Opening History reads only the saved index. Check it before another review.
        let stillSaved = app.descendants(matching: .any).matching(identifier: "embedded-history-saved-" + firstID).firstMatch
        XCTAssertTrue(stillSaved.waitForExistence(timeout: 30))
        XCTAssertEqual(stillSaved.label, originalReceipt)
        let final = reviewedRows()
        XCTAssertEqual(final.stored, initial.stored.union([firstID]))
        XCTAssertFalse(final.options.contains(firstID))
        XCTAssertTrue(final.options.isSuperset(of: initial.options))
        XCTAssertEqual(final.options.subtracting(initial.options).count, 1,
                       "Only the one approved post-timeout read should create a new task")
        shot("11-after-timeout-receipt-intact"); closeHistory()
        XCTAssertEqual(app.state, .runningForeground)
    }
}
