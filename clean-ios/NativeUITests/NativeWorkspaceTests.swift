import XCTest
import UIKit

/// Run only on a fresh disposable simulator with the repository's TLS fixture.
@MainActor
final class NativeWorkspaceTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func photo(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Native-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func press(_ el: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(el.waitForExistence(timeout: 15), "Missing control", file: file, line: line)
        XCTAssertTrue(el.isHittable, "Control exists but cannot receive a real tap", file: file, line: line)
        el.tap()
    }

    private func type(_ el: XCUIElement, _ value: String, clear: Bool = false) {
        press(el)
        if clear, let existing = el.value as? String, !existing.isEmpty, existing != el.placeholderValue {
            el.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        el.typeText(value)
    }

    private func submit(_ app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            press(keyboard.buttons["Done"])
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
            XCTAssertTrue(app.navigationBars["Runtime connection"].exists, "Done must dismiss, not connect")
        }
        press(app.buttons["runtime-connect-submit"])
    }

    private func navigate(_ app: XCUIApplication, _ id: String) {
        let target = app.buttons[id]
        if !target.isHittable { press(app.buttons["native-chat-navigation"]) }
        press(target)
    }

    private func signalFixture(_ path: String = "/__native/release") async throws {
        // This tells only the local test server to finish an already-received request.
        var request = URLRequest(url: try XCTUnwrap(URL(string: "https://[::1]:4445" + path)))
        request.httpMethod = "POST"
        request.setValue("Bearer personal-provider-fixture-key", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let deadline = ProcessInfo.processInfo.systemUptime + 18
        repeat {
            let (_, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode
            if code == 204 { return }
            guard code == 409 else { XCTFail("Fixture release returned \(code ?? 0)"); return }
            try await Task.sleep(nanoseconds: 100_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        XCTFail("No request reached the authenticated model endpoint")
    }

    private func checkStream(_ app: XCUIApplication, reduced: Bool) async throws {
        let mode = reduced ? "reduced" : "full"
        let path = "/__native/motion/" + mode
        let composer = app.textViews["native-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 30))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        press(app.buttons["native-chat-model"])
        press(app.buttons["Ollama (local)"])
        try await NativeOrbEvidence.check(app, id: "native-orb-silver", name: mode + "-idle", reduced: reduced, in: self)

        type(composer, "Motion proof " + mode)
        press(app.buttons["native-chat-send"])
        try await signalFixture(path + "-complete/waiting")
        XCTAssertTrue(app.descendants(matching: .any)["native-chat-thinking"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["ORBIT"].exists)
        try await NativeOrbEvidence.check(app, id: "native-orb-waiting", name: mode + "-thinking", reduced: reduced, in: self)
        photo(mode + "-thinking")
        try await signalFixture(path + "-complete/first")
        XCTAssertTrue(app.staticTexts["ORBIT"].waitForExistence(timeout: 10), "First token must be visible before completion")
        XCTAssertTrue(app.descendants(matching: .any)["native-chat-streaming"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["ORBIT landed."].exists)
        try await NativeOrbEvidence.check(app, id: "native-orb-response", name: mode + "-streaming", reduced: reduced, in: self)
        photo(mode + "-partial-reply")
        try await signalFixture(path + "-complete/finish")
        XCTAssertTrue(app.staticTexts["ORBIT landed."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["native-chat-reply-complete"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["native-chat-stop"].exists)
        try await NativeOrbEvidence.check(app, id: "native-orb-response", name: mode + "-completed", reduced: reduced, in: self)
        photo(mode + "-completed-reply")

        press(app.buttons["native-chat-new"])
        type(composer, "Stop proof " + mode)
        press(app.buttons["native-chat-send"])
        try await signalFixture(path + "-stop/waiting")
        try await signalFixture(path + "-stop/first")
        XCTAssertTrue(app.staticTexts["ORBIT"].waitForExistence(timeout: 8))
        press(app.buttons["native-chat-stop"])
        try await signalFixture(path + "-stop/cancelled")
        XCTAssertTrue(app.descendants(matching: .any)["native-chat-incomplete"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["native-chat-reply-complete"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["native-chat-thinking"].exists)
        photo(mode + "-cancelled")
        press(app.buttons["native-chat-new"])
    }

    func testNativeConnectionChatAndReadOnlyBridge() async throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OMHNativeMotionEvidence"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        XCTAssertTrue(app.buttons["Connect runtime"].waitForExistence(timeout: 15),
                      "Use a fresh simulator; do not erase a person's configuration to run this test")
        XCTAssertFalse(app.webViews.firstMatch.exists)
        photo("01-terminal")
        press(app.buttons["Connect runtime"])
        let url = app.textFields["https://runtime.example"]
        let token = app.secureTextFields["Runtime access token"]
        type(url, "http://localhost")
        type(token, String(repeating: "a", count: 32))
        submit(app)
        XCTAssertTrue(app.staticTexts["runtime-connect-error"].waitForExistence(timeout: 8))
        type(url, "https://[::1]:4443", clear: true)
        submit(app)
        XCTAssertTrue(app.staticTexts["workspace-startup-error"].waitForExistence(timeout: 35))
        XCTAssertFalse(app.textViews["native-chat-composer"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        photo("02-authentication-rejected")
        press(app.buttons["Retry"])
        XCTAssertTrue(app.staticTexts["workspace-startup-error"].waitForExistence(timeout: 35))
        press(app.buttons["Edit connection"])
        type(token, "runtime-simulator-fixture-not-a-secret")
        submit(app)
        let composer = app.textViews["native-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 30))
        XCTAssertFalse(app.webViews.firstMatch.exists, "Chat must not depend on a full-screen OR hidden web workspace")
        photo("03-connected-chat")

        let plan = app.buttons["native-chat-suggestion-plan"]
        press(plan)
        let suggested = composer.value as? String
        XCTAssertEqual(suggested, "Plan a project")
        press(app.buttons["native-chat-new"])
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(app.buttons["native-chat-provider-settings"].waitForExistence(timeout: 10))
            photo("04-landscape-sidebar")
        }
        try await checkStream(app, reduced: false)
        app.terminate()
        // Application-scoped override exercises the same no-motion rendering branch.
        // It is not proof that a user changed the OS Settings app.
        app.launchArguments = ["-OMHNativeMotionEvidence", "-OMHNativeReduceMotionEvidence"]
        app.launch()
        try await checkStream(app, reduced: true)
        type(composer, "Native card proof")
        press(app.buttons["native-chat-send"])
        let table = app.descendants(matching: .any)["native-chat-openui-table"]
        XCTAssertTrue(table.waitForExistence(timeout: 15), "The completed canonical table must render as native content")
        XCTAssertTrue(app.staticTexts["Progress"].exists)
        XCTAssertTrue(table.staticTexts["Task"].exists)
        XCTAssertTrue(table.staticTexts["Build"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        photo("09-native-openui-table")
        press(app.buttons["native-chat-new"])
        navigate(app, "native-chat-provider-settings")
        XCTAssertTrue(app.navigationBars["Custom model provider"].waitForExistence(timeout: 8))
        type(app.textFields["HTTPS chat completions URL"], "https://[::1]:4445/v1/chat/completions")
        type(app.textFields["Model ID"], "fixture/model")
        type(app.secureTextFields["Bearer key"], "personal-provider-fixture-key")
        let save = app.buttons["Save provider"]
        if !save.isHittable { app.swipeUp() }
        press(save)
        XCTAssertTrue(app.navigationBars["Custom model provider"].waitForNonExistence(timeout: 10))
        press(app.buttons["native-chat-model"])
        press(app.buttons["Custom API"])
        type(composer, "Verify the custom API")
        XCTAssertEqual(composer.value as? String, "Verify the custom API")
        press(app.buttons["native-chat-send"])
        XCTAssertTrue(app.buttons["native-chat-stop"].waitForExistence(timeout: 8))
        photo("05-waiting-for-model")
        try await signalFixture()
        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Custom HTTPS model replied.")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        photo("06-model-reply")

        navigate(app, "native-chat-bridge")
        XCTAssertTrue(app.navigationBars["MCP Bridge"].waitForExistence(timeout: 10))
        type(app.textFields["https://bridge.example/mcp"], "https://[::1]:4444/mcp")
        type(app.secureTextFields["Bridge access token"], "bridge-simulator-fixture-not-a-secret")
        let go = app.keyboards.buttons["Go"]
        if go.isHittable { press(go) } else { press(app.buttons["Connect and list tools"]) }
        let review = app.buttons["Review tool call"]
        XCTAssertTrue(review.waitForExistence(timeout: 30))
        if !review.isHittable { app.swipeUp() }
        press(review)
        let prompt = app.alerts["Allow this read-only call?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        photo("07-bridge-approval")
        press(prompt.buttons["Deny"])
        XCTAssertTrue(app.staticTexts["Denied. No call sent."].waitForExistence(timeout: 8))
        press(review)
        press(prompt.buttons["Allow once"])
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "read_only", "observations")).firstMatch.waitForExistence(timeout: 30))
        photo("08-bridge-result")
        press(app.buttons["Done"])

        app.terminate()
        app.launch()
        XCTAssertTrue(composer.waitForExistence(timeout: 30), "A saved runtime must authenticate again, not open a web interface")
        XCTAssertFalse(app.webViews.firstMatch.exists)
        navigate(app, "native-chat-provider-settings")
        press(app.buttons["Remove provider"])
        XCTAssertTrue(app.navigationBars["Custom model provider"].waitForNonExistence(timeout: 10))
        press(app.buttons["native-chat-model"])
        XCTAssertFalse(app.buttons["Custom API"].exists)
        press(app.buttons["Configure model provider"])
        XCTAssertFalse(app.buttons["Remove provider"].exists)
        press(app.buttons["Cancel"])
        navigate(app, "native-chat-connection")
        press(app.buttons["Disconnect"])
        XCTAssertTrue(app.buttons["Connect runtime"].waitForExistence(timeout: 10))
        XCTAssertFalse(composer.exists)
    }
}
