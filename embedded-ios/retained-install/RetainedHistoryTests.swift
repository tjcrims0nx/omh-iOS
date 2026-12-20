import XCTest

@MainActor
final class RetainedHistoryTests: XCTestCase {
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "Retained-" + name
        a.lifetime = .keepAlways
        add(a)
    }
    private func expose(_ target: XCUIElement, in app: XCUIApplication) {
        // A real swipe through the form is required on compact screens. Never
        // substitute a coordinate tap, accessibility action or app test hook.
        for _ in 0..<4 {
            if target.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertTrue(target.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    }
    private func openWorkspace(_ app: XCUIApplication) {
        app.launchArguments = ["-runtimeAddress", "https://not-a-harness.invalid"]
        app.launch()
        XCTAssertTrue(app.textViews["native-chat-composer"].waitForExistence(timeout: 200))
        let settings = app.buttons["native-chat-connection"]
        if !settings.isHittable {
            let menu = app.buttons["native-chat-navigation"]
            XCTAssertTrue(menu.waitForExistence(timeout: 20))
            menu.tap()
        }
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 12))
        settings.tap()
        XCTAssertTrue(app.navigationBars["On-device Harness"].waitForExistence(timeout: 12))
    }

    func testSeedOneApprovedReceiptInOlderInstalledApp() {
        continueAfterFailure = false
        executionTimeAllowance = 12 * 60
        let app = XCUIApplication()
        openWorkspace(app)
        let review = app.buttons["embedded-review-workspace"]
        XCTAssertTrue(review.wait(for: \.isHittable, toEqual: true, timeout: 12))
        review.tap()
        let prompt = app.alerts["Allow a read-only workspace check?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 12))
        prompt.buttons["Allow once"].tap()
        XCTAssertTrue(app.staticTexts["embedded-workspace-result"].wait(for: \.label,
            toEqual: "OpenMind Harness local workspace verified.", timeout: 75))
        shot("01-seed-approved")
        app.terminate()
    }

    func testReviewSelectSaveAndReopenWithoutReexecution() {
        continueAfterFailure = false
        executionTimeAllowance = 12 * 60
        let app = XCUIApplication()
        openWorkspace(app)
        let history = app.buttons["embedded-open-history"]
        expose(history, in: app)
        history.tap()
        let review = app.buttons["embedded-review-history"]
        expose(review, in: app)
        review.tap()
        let options = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "embedded-history-select-"))
        XCTAssertTrue(options.firstMatch.waitForExistence(timeout: 30))
        XCTAssertEqual(options.count, 1)
        let row = options.firstMatch
        let id = String(row.identifier.dropFirst("embedded-history-select-".count))
        XCTAssertEqual(UUID(uuidString: id)?.uuidString.lowercased(), id)
        shot("02-reviewed")
        row.tap()
        let save = app.buttons["embedded-save-history"]
        expose(save, in: app)
        save.tap()
        let saved = app.descendants(matching: .any).matching(identifier: "embedded-history-saved-" + id).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 30))
        XCTAssertTrue(saved.label.lowercased().contains(id))
        shot("03-saved")
        app.terminate()
        openWorkspace(app)
        expose(history, in: app)
        history.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 30))
        XCTAssertTrue(saved.label.lowercased().contains(id))
        shot("04-saved-after-relaunch")
        app.terminate()
    }
}
