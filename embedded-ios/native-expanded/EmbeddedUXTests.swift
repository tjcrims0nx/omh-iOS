import XCTest
import UIKit

@MainActor
final class EmbeddedUXTests: XCTestCase {
    private func screen(_ name: String) {
        let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        item.name = "Embedded-Beta-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    private func namedControl(_ app: XCUIApplication, id: String) {
        let target = app.buttons[id]
        if !target.isHittable {
            let menu = app.buttons["native-chat-navigation"]
            XCTAssertTrue(menu.waitForExistence(timeout: 12))
            menu.tap()
        }
        XCTAssertTrue(target.waitForExistence(timeout: 12))
        XCTAssertTrue(target.isHittable)
        target.tap()
    }

    private func type(_ control: XCUIElement, text: String) {
        XCTAssertTrue(control.waitForExistence(timeout: 12))
        control.tap()
        control.typeText(text)
    }

    private func expectEndpoint(_ control: XCUIElement, equals expected: String) throws {
        let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: control)
        guard XCTWaiter.wait(for: [value], timeout: 8) == .completed else {
            XCTFail("Provider endpoint did not contain the full expected URL after editing")
            throw URLError(.badURL)
        }
    }

    private func fixtureControl(_ suffix: String, expected: Int) async throws {
        let url = try XCTUnwrap(URL(string: "https://[::1]:4445/__embedded-test/" + suffix))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer embedded-provider-fixture-key", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        repeat {
            let (_, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode
            if code == expected { return }
            guard code == 409 else {
                XCTFail("Unexpected provider test-control HTTP status")
                throw URLError(.badServerResponse)
            }
            try await Task.sleep(nanoseconds: 120_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        XCTFail("The expected real HTTPS provider request did not reach its required state")
        throw URLError(.timedOut)
    }

    func testEmbeddedNativeNavigationDraftAndOwnHTTPSProvider() async throws {
        continueAfterFailure = false
        executionTimeAllowance = 15 * 60
        let app = XCUIApplication()
        app.launchArguments = ["-runtimeAddress", "https://not-a-harness.invalid"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let composer = app.textViews["native-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 200))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(app.buttons["native-chat-provider-settings"].waitForExistence(timeout: 12))
            screen("iPad-landscape")
        }

        let plan = app.buttons["native-chat-suggestion-plan"]
        XCTAssertTrue(plan.waitForExistence(timeout: 12))
        plan.tap()
        XCTAssertEqual(composer.value as? String, "Plan a project")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        type(composer, text: " mobile")
        let actualDraft = try XCTUnwrap(composer.value as? String)
        XCTAssertTrue(actualDraft.contains("Plan a project") && actualDraft.contains("mobile"))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        screen("visible-keyboard-and-header")
        let header = app.buttons["native-chat-new"]
        XCTAssertTrue(header.isHittable)
        header.tap()
        let alert = app.alerts["Start a new chat?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(composer.value as? String, actualDraft)
        XCTAssertTrue(header.isHittable)
        header.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        alert.buttons["Discard chat and draft"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8))

        namedControl(app, id: "native-chat-provider-settings")
        let provider = app.navigationBars["Custom model provider"]
        XCTAssertTrue(provider.waitForExistence(timeout: 10))
        let endpoint = app.textFields["HTTPS chat completions URL"]
        let model = app.textFields["Model ID"]
        let key = app.secureTextFields["Bearer key"]
        let save = app.buttons["personal-provider-save"]
        let insecureEndpoint = "http://[::1]:4445/v1/chat/completions"
        let secureEndpoint = "https://[::1]:4445/v1/chat/completions"
        type(endpoint, text: insecureEndpoint)
        try expectEndpoint(endpoint, equals: insecureEndpoint)
        type(model, text: "fixture/local")
        type(key, text: "embedded-provider-fixture-key")
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 10))
        save.tap()
        let rejected = app.staticTexts["personal-provider-error"]
        XCTAssertTrue(rejected.waitForExistence(timeout: 8))
        XCTAssertTrue(provider.exists)
        screen("own-provider-rejected-http")

        // A normal tap inside an existing URL does not place the caret at its end.
        // Use the actual clear control and verify the replacement, not a backspace count.
        let clearEndpoint = app.buttons["personal-provider-clear-url"]
        XCTAssertTrue(clearEndpoint.wait(for: \.isHittable, toEqual: true, timeout: 10))
        clearEndpoint.tap()
        XCTAssertTrue(clearEndpoint.waitForNonExistence(timeout: 8))
        type(endpoint, text: secureEndpoint)
        try expectEndpoint(endpoint, equals: secureEndpoint)
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 10))
        save.tap()
        guard provider.waitForNonExistence(timeout: 12) else {
            screen("own-provider-valid-save-failure")
            XCTFail(rejected.exists ? "The corrected HTTPS settings were rejected" : "Save provider did not close the settings form")
            throw URLError(.cannotWriteToFile)
        }

        let picker = app.buttons["native-chat-model"]
        XCTAssertTrue(picker.waitForExistence(timeout: 12))
        picker.tap()
        let custom = app.buttons["Custom API"]
        XCTAssertTrue(custom.waitForExistence(timeout: 12))
        custom.tap()
        type(composer, text: "Embedded provider proof")
        let sendReplyProof = app.buttons["native-chat-send"]
        XCTAssertTrue(sendReplyProof.isHittable)
        sendReplyProof.tap()
        XCTAssertTrue(app.staticTexts["Embedded provider proof"].waitForExistence(timeout: 12))
        try await fixtureControl("awaiting", expected: 204)
        XCTAssertTrue(app.descendants(matching: .any)["native-chat-thinking"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["Verified own HTTPS provider reply."].exists)
        screen("awaiting-own-https-model")
        try await fixtureControl("release", expected: 204)
        XCTAssertTrue(app.staticTexts["Verified own HTTPS provider reply."].waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["native-chat-reply-complete"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        screen("own-https-model-responded")

        header.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        alert.buttons["Discard chat and draft"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
        type(composer, text: "Embedded provider stop proof")
        let sendStopProof = app.buttons["native-chat-send"]
        XCTAssertTrue(sendStopProof.isHittable)
        sendStopProof.tap()
        XCTAssertTrue(app.staticTexts["Embedded provider stop proof"].waitForExistence(timeout: 12))
        try await fixtureControl("awaiting-stop", expected: 204)
        let stop = app.buttons["native-chat-stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 12))
        stop.tap()
        try await fixtureControl("cancelled", expected: 204)
        let status = app.staticTexts["native-chat-status"]
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Reply stopped.", timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["native-chat-reply-complete"].exists)
        screen("own-model-stopped")

        app.terminate()
        app.launch()
        XCTAssertTrue(composer.waitForExistence(timeout: 120))
        picker.tap()
        XCTAssertTrue(custom.waitForExistence(timeout: 12), "Saved app-local provider did not survive real app relaunch")
        XCTAssertFalse(app.buttons["Connect runtime"].exists)
    }
}
