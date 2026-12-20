import XCTest
import UIKit

@MainActor
final class EmbeddedHostedSSETests: XCTestCase {
    private let endpoint = "https://[::1]:4446"
    private let modelKey = "embedded-sse-model-fixture-key"
    private let controlKey = "embedded-sse-control-fixture-key"

    private struct SetupFailure: LocalizedError {
        let errorDescription: String?

        init(_ message: String) { errorDescription = message }
    }

    private func shot(_ name: String) {
        let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        item.name = "Embedded-SSE-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    private func exact(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func control(_ name: String) async throws {
        let url = try XCTUnwrap(URL(string: endpoint + "/__native-sse/" + name))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer " + controlKey, forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        repeat {
            let (_, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode
            if code == 204 { return }
            guard code == 409 else { throw URLError(.badServerResponse) }
            try await Task.sleep(nanoseconds: 120_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        XCTFail("The real HTTPS SSE fixture didn't observe the expected state: " + name)
        throw URLError(.timedOut)
    }

    private func type(_ value: String, into field: XCUIElement, in app: XCUIApplication) {
        EmbeddedKeyboardAcceptance.enter(value, into: field, in: app)
    }

    private func openProviderSettings(_ app: XCUIApplication) {
        let target = app.buttons["native-chat-provider-settings"]
        if !target.isHittable {
            let navigation = app.buttons["native-chat-navigation"]
            XCTAssertTrue(navigation.waitForExistence(timeout: 12))
            navigation.tap()
        }
        XCTAssertTrue(target.waitForExistence(timeout: 12) && target.isHittable)
        target.tap()
        XCTAssertTrue(app.navigationBars["Custom model provider"].waitForExistence(timeout: 10))
    }

    private func submit(_ text: String, in app: XCUIApplication) {
        let composer = app.textViews["native-chat-composer"]
        type(text, into: composer, in: app)
        guard composer.value as? String == text else {
            shot("failure-composer-editing")
            let observed = (composer.value as? String)?.utf8.count ?? 0
            XCTFail("Composer did not contain the exact full prompt (expected \(text.utf8.count) UTF-8 bytes, observed \(observed))")
            return
        }
        let send = app.buttons["native-chat-send"]
        XCTAssertTrue(send.isHittable)
        send.tap()
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 12))
    }

    private func newChat(_ app: XCUIApplication) {
        let button = app.buttons["native-chat-new"]
        XCTAssertTrue(button.waitForExistence(timeout: 12) && button.isHittable)
        button.tap()
        let alert = app.alerts["Start a new chat?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        alert.buttons["Discard chat and draft"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
    }

    private func selectCustom(_ app: XCUIApplication) {
        let picker = app.buttons["native-chat-model"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.tap()
        let custom = app.buttons["Custom API"]
        XCTAssertTrue(custom.waitForExistence(timeout: 12))
        custom.tap()
    }

    private func configureStreamingProvider(_ app: XCUIApplication) throws {
        openProviderSettings(app)
        let json = app.buttons["personal-provider-mode-json"]
        let stream = app.buttons["personal-provider-mode-sse"]
        let selection = app.staticTexts["personal-provider-mode-selection"]
        if !stream.isHittable { app.swipeUp() }
        guard json.waitForExistence(timeout: 8), stream.waitForExistence(timeout: 8),
              stream.isHittable,
              selection.wait(for: \.label, toEqual: "Selected: Complete JSON", timeout: 8) else {
            shot("failure-response-mode-default")
            throw SetupFailure("Response mode controls did not offer Complete JSON as the default")
        }
        stream.tap()
        guard selection.wait(for: \.label, toEqual: "Selected: Stream replies", timeout: 8) else {
            shot("failure-response-mode-selection")
            throw SetupFailure("One tap on the Stream replies button did not change the visible selection")
        }
        shot("00-stream-mode-enabled-before-key-entry")

        let address = endpoint + "/v1/chat/completions"
        let urlField = app.textFields["HTTPS chat completions URL"]
        let modelField = app.textFields["Model ID"]
        if !urlField.isHittable { app.swipeDown() }
        type(address, into: urlField, in: app)
        guard urlField.value as? String == address else {
            shot("failure-provider-endpoint-editing")
            let observed = (urlField.value as? String)?.utf8.count ?? 0
            throw SetupFailure("Settings did not retain the full fixture HTTPS URL (expected \(address.utf8.count) UTF-8 bytes, observed \(observed))")
        }
        type("fixture/sse-own", into: modelField, in: app)
        guard modelField.value as? String == "fixture/sse-own" else {
            throw SetupFailure("Settings did not retain the exact fixture model")
        }
        type(modelKey, into: app.secureTextFields["Bearer key"], in: app)
        let providerSheet = app.navigationBars["Custom model provider"]
        let save = app.buttons["personal-provider-save"]
        guard save.waitForExistence(timeout: 8) && save.isHittable else {
            throw SetupFailure("Provider Save is not reachable while entering credentials")
        }
        save.tap()
        guard providerSheet.waitForNonExistence(timeout: 12) else {
            let error = app.staticTexts["personal-provider-error"]
            throw SetupFailure(error.exists
                ? "The provider form rejected the entered fixture settings"
                : "The provider form remained open after tapping Save")
        }
    }

    func testEmbeddedOwnHTTPSProviderStreamsRichReplyAndCancelsWithoutFallback() async throws {
        continueAfterFailure = false
        executionTimeAllowance = 18 * 60
        let app = XCUIApplication()
        app.launchArguments = ["-runtimeAddress", "https://not-a-harness.invalid", "-OMHNativeMotionEvidence"]
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        else { XCUIDevice.shared.orientation = .portrait }
        app.launch()
        XCTAssertTrue(app.textViews["native-chat-composer"].waitForExistence(timeout: 220),
                      "The embedded runtime must be usable without a remote Harness host")
        XCTAssertFalse(app.webViews.firstMatch.exists)
        try configureStreamingProvider(app)
        selectCustom(app)
        try await NativeOrbEvidence.check(app, id:"native-orb-silver", name:"Embedded-SSE-full-idle", reduced:false, in:self)

        let thinking = exact(app, "native-chat-thinking")
        let streaming = exact(app, "native-chat-streaming")
        let complete = exact(app, "native-chat-reply-complete")
        let preview = exact(app, "native-chat-openui-preview-heading")
        let settled = exact(app, "native-chat-openui-settled-heading")
        let table = exact(app, "native-chat-openui-table")

        submit("Own SSE reply proof", in: app)
        try await control("reply/waiting")
        XCTAssertTrue(thinking.waitForExistence(timeout: 12))
        XCTAssertFalse(preview.exists)
        XCTAssertFalse(table.exists)
        try await NativeOrbEvidence.check(app, id:"native-orb-waiting", name:"Embedded-SSE-full-thinking", reduced:false, in:self)
        shot("01-provider-thinking-before-any-delta")

        try await control("reply/first")
        XCTAssertTrue(streaming.waitForExistence(timeout: 12))
        XCTAssertTrue(preview.waitForExistence(timeout: 12))
        XCTAssertEqual(preview.label, "Progress")
        XCTAssertTrue(preview.frame.intersects(app.frame))
        XCTAssertFalse(settled.exists)
        XCTAssertFalse(table.exists)
        XCTAssertFalse(complete.exists)
        XCTAssertTrue(app.buttons["native-chat-stop"].exists)
        try await NativeOrbEvidence.check(app, id:"native-orb-response", name:"Embedded-SSE-full-receiving", reduced:false, in:self)
        shot("02-real-openui-heading-while-provider-held")

        try await control("reply/finish")
        XCTAssertTrue(complete.waitForExistence(timeout: 12))
        XCTAssertTrue(settled.waitForExistence(timeout: 10))
        XCTAssertEqual(settled.label, "Progress")
        XCTAssertTrue(table.waitForExistence(timeout: 10))
        XCTAssertTrue(table.staticTexts["Task"].exists)
        XCTAssertTrue(table.staticTexts["Build"].exists)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8))
        XCTAssertFalse(streaming.exists)
        XCTAssertFalse(app.buttons["native-chat-stop"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        try await NativeOrbEvidence.check(app, id:"native-orb-response", name:"Embedded-SSE-full-settled", reduced:false, in:self)
        shot("03-completed-native-table-from-real-sse")

        newChat(app)
        submit("Own SSE stop proof", in: app)
        try await control("stop/waiting")
        try await control("stop/first")
        XCTAssertTrue(app.staticTexts["Only the real first chunk"].waitForExistence(timeout: 10))
        XCTAssertTrue(streaming.exists)
        app.buttons["native-chat-stop"].tap()
        try await control("stop/closed") // verifies the real HTTPS connection closed in a byte-free hold
        XCTAssertTrue(exact(app, "native-chat-incomplete").waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Only the real first chunk"].exists)
        XCTAssertFalse(complete.exists)
        shot("04-provider-stream-cancelled-with-partial-retained")

        newChat(app)
        submit("Own SSE no downgrade", in: app)
        let status = app.staticTexts["native-chat-status"]
        XCTAssertTrue(status.wait(for: \.label, toEqual: "The custom HTTPS endpoint did not return an SSE stream. You can turn off Stream replies in provider settings.", timeout: 15))
        XCTAssertFalse(app.staticTexts["Do not display a downgraded reply"].exists)
        XCTAssertFalse(complete.exists)
        newChat(app)
        submit("Own SSE no redirect", in: app)
        XCTAssertTrue(status.wait(for: \.label, toEqual: "The custom HTTPS endpoint rejected the request (HTTP 307).", timeout: 15))
        XCTAssertFalse(complete.exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)

        // A fresh native process tests the same app Reduce Motion branch; the
        // saved test provider and its explicit stream preference must survive.
        app.terminate()
        app.launchArguments += ["-OMHNativeReduceMotionEvidence"]
        app.launch()
        XCTAssertTrue(app.textViews["native-chat-composer"].waitForExistence(timeout: 220))
        selectCustom(app)
        try await NativeOrbEvidence.check(app, id:"native-orb-silver", name:"Embedded-SSE-reduced-idle", reduced:true, in:self)
        submit("Own reduced SSE proof", in: app)
        try await control("reduced/waiting")
        XCTAssertTrue(thinking.waitForExistence(timeout: 12))
        XCTAssertFalse(preview.exists)
        try await NativeOrbEvidence.check(app, id:"native-orb-waiting", name:"Embedded-SSE-reduced-thinking", reduced:true, in:self)
        try await control("reduced/first")
        XCTAssertTrue(streaming.waitForExistence(timeout: 12))
        XCTAssertTrue(preview.waitForExistence(timeout: 12))
        XCTAssertEqual(preview.label, "Progress")
        XCTAssertFalse(table.exists)
        XCTAssertFalse(complete.exists)
        try await NativeOrbEvidence.check(app, id:"native-orb-response", name:"Embedded-SSE-reduced-receiving", reduced:true, in:self)
        shot("05-reduced-motion-genuine-held-preview")
        try await control("reduced/finish")
        XCTAssertTrue(complete.waitForExistence(timeout: 12))
        XCTAssertTrue(settled.waitForExistence(timeout: 10))
        XCTAssertEqual(settled.label, "Progress")
        XCTAssertTrue(table.waitForExistence(timeout: 10))
        XCTAssertTrue(table.staticTexts["Task"].exists)
        XCTAssertTrue(table.staticTexts["Build"].exists)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        try await NativeOrbEvidence.check(app, id:"native-orb-response", name:"Embedded-SSE-reduced-settled", reduced:true, in:self)
        shot("06-reduced-motion-native-table")

        // Do not leave the SSE test key or mode behind for JSON compatibility
        // or subsequent test processes using this same simulator keychain.
        openProviderSettings(app)
        let remove = app.buttons["Remove provider"]
        if !remove.isHittable { app.swipeUp() }
        XCTAssertTrue(remove.isHittable)
        remove.tap()
        XCTAssertTrue(app.navigationBars["Custom model provider"].waitForNonExistence(timeout: 12))
        let picker = app.buttons["native-chat-model"]
        XCTAssertTrue(picker.waitForExistence(timeout: 12))
        if picker.isEnabled {
            picker.tap()
            XCTAssertFalse(app.buttons["Custom API"].exists)
        }
    }
}
