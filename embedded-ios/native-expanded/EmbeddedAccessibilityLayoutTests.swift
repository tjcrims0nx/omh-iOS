import ImageIO
import UIKit
import Vision
import XCTest

/// These scenarios exercise the production embedded app in a disposable
/// simulator. They neither configure a model/bridge nor simulate a shell.
@MainActor
final class EmbeddedAccessibilityLayoutTests: XCTestCase {
    private enum LayoutFailure: Error {
        case missingControl, unusableControl, orientation, startup, incorrectDraft, unsupportedAudit
    }

    private func evidence(_ name: String) {
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Embedded-Layout-" + name
        capture.lifetime = .keepAlways
        add(capture)
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) throws {
        guard element.waitForExistence(timeout: 12),
              element.isHittable || element.wait(for: \.isHittable, toEqual: true, timeout: 6) else {
            evidence("failure-control-" + String(line))
            XCTFail("The expected real control cannot be tapped", file: file, line: line)
            throw LayoutFailure.missingControl
        }
        element.tap()
    }

    private func visibleButton(_ name: String, in app: XCUIApplication,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        // The embedded/local and optional/external Bridge use nested sheets.
        // Only the active sheet's on-screen Done control may be activated.
        let buttons = app.buttons.matching(identifier: name)
        guard buttons.firstMatch.waitForExistence(timeout: 10) else {
            XCTFail("The expected active sheet has no button", file: file, line: line)
            throw LayoutFailure.missingControl
        }
        let hittable = buttons.allElementsBoundByIndex.filter { $0.isHittable }
        guard hittable.count == 1, let action = hittable.first else {
            evidence("failure-sheet-action-" + String(line))
            XCTFail("Exactly one on-screen sheet button was expected", file: file, line: line)
            throw LayoutFailure.unusableControl
        }
        try tap(action, file: file, line: line)
    }

    private func navigate(_ id: String, in app: XCUIApplication) throws {
        let action = app.buttons[id]
        if !action.isHittable {
            try tap(app.buttons["native-chat-navigation"])
        }
        try tap(action)
    }

    private func requireOnScreen(_ element: XCUIElement, in app: XCUIApplication,
                                 minimum: CGFloat = 1, file: StaticString = #filePath,
                                 line: UInt = #line) throws {
        let ready = element.waitForExistence(timeout: 12)
        let frame = ready ? element.frame : .zero
        let bounds = app.frame.insetBy(dx: -1, dy: -1)
        guard ready, !frame.isEmpty, frame.width >= minimum, frame.height >= minimum,
              bounds.contains(frame), element.isHittable else {
            evidence("failure-geometry-" + String(line))
            XCTFail("The control must be visible, tappable and within the app window", file: file, line: line)
            throw LayoutFailure.unusableControl
        }
    }

    private func requireDraft(_ expected: String, composer: XCUIElement,
                              file: StaticString = #filePath, line: UInt = #line) async throws {
        // The exact iPad failure showed the correct draft in the native editor
        // despite XCUI's value predicate failing. Prove the editable field's
        // rendered pixels, not a separate label/suggestion or an app test hook.
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        repeat {
            if composer.exists, composer.isHittable,
               let rendered = try? renderedDraft(in: composer), rendered == expected { return }
            try await Task.sleep(nanoseconds: 180_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        evidence("failure-draft-" + String(line))
        XCTFail("The exact draft was not visible in the native composer", file: file, line: line)
        throw LayoutFailure.incorrectDraft
    }

    private func renderedDraft(in composer: XCUIElement) throws -> String {
        let image = composer.screenshot().image
        let pixels = try XCTUnwrap(image.cgImage)
        let orientation: CGImagePropertyOrientation
        switch image.imageOrientation {
        case .up: orientation = .up
        case .down: orientation = .down
        case .left: orientation = .left
        case .right: orientation = .right
        case .upMirrored: orientation = .upMirrored
        case .downMirrored: orientation = .downMirrored
        case .leftMirrored: orientation = .leftMirrored
        case .rightMirrored: orientation = .rightMirrored
        @unknown default: throw LayoutFailure.incorrectDraft
        }
        let read = VNRecognizeTextRequest()
        read.recognitionLevel = .accurate
        read.recognitionLanguages = ["en-US"]
        read.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: pixels, orientation: orientation, options: [:]).perform([read])
        // All synthetic drafts are single-line. Include every recognized chunk
        // in reading order so a matching substring cannot hide added text.
        return (read.results ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
    }

    private func rotate(to orientation: UIDeviceOrientation, app: XCUIApplication) async throws {
        XCUIDevice.shared.orientation = orientation
        let deadline = ProcessInfo.processInfo.systemUptime + 18
        repeat {
            let frame = app.frame
            // The XCUIDevice setter alone is not proof that the app rotated.
            if !frame.isEmpty && (orientation.isLandscape ? frame.width > frame.height : frame.height > frame.width) {
                return
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        evidence("failure-orientation")
        XCTFail("The actual app window never reached the requested aspect ratio")
        throw LayoutFailure.orientation
    }

    private func launch(_ app: XCUIApplication) throws -> XCUIElement {
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-runtimeAddress", "https://not-a-harness.invalid"]
        app.launch()
        let composer = app.textViews["native-chat-composer"]
        guard composer.waitForExistence(timeout: 200) else {
            evidence("failure-startup")
            let status = app.staticTexts["embedded-startup-status"]
            let label = status.exists ? status.label : ""
            // CI receives only the app's allowlisted static
            // diagnostic. Do not emit any arbitrary accessible text.
            let safe = #"^The bundled Harness could not verify (the private local session|the bundled runtime identity|the on-device model catalog): (authorization rejected|local connection timed out|local connection blocked by network policy|local connection unavailable|invalid or unexpected runtime response|HTTP [1-5][0-9]{2}|unexpected local startup failure)\. Nothing was sent to an external runtime\.$"#
            let details = label.range(of: safe, options: .regularExpression) != nil
                ? label : "No recognized handshake detail was visible."
            XCTFail("The production embedded composer never appeared. " + details)
            throw LayoutFailure.startup
        }
        XCTAssertFalse(app.webViews.firstMatch.exists)
        XCTAssertFalse(app.buttons["Connect runtime"].exists)
        return composer
    }

    func testEmbeddedSettingsRotateAndStopWithoutExposingShell() async throws {
        continueAfterFailure = false
        executionTimeAllowance = 12 * 60
        let app = XCUIApplication()
        let composer = try launch(app)
        defer { XCUIDevice.shared.orientation = .portrait }
        try await rotate(to: .portrait, app: app)
        let newChat = app.buttons["native-chat-new"]
        let fileControl = app.buttons["native-chat-attach"]
        XCTAssertTrue(fileControl.waitForExistence(timeout: 8))
        XCTAssertEqual(fileControl.label, "Add files")
        XCTAssertFalse(fileControl.isEnabled, "No attachment-capable provider has been selected; the app must not offer file import")
        try requireOnScreen(newChat, in: app, minimum: 43.5)
        try requireOnScreen(composer, in: app)

        if UIDevice.current.userInterfaceIdiom == .phone {
            try requireOnScreen(app.buttons["native-chat-navigation"], in: app, minimum: 43.5)
        }
        // Exercise actual UIKit text input before the separate suggestion.
        // Never select a provider, send a message, or set the value directly.
        try tap(composer)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        let typedDraft = "Layout proof"
        composer.typeText(typedDraft)
        try tap(app.buttons["native-chat-dismiss-keyboard"])
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
        try await requireDraft(typedDraft, composer: composer)

        let draft = "Explain a concept"
        try tap(app.buttons["native-chat-suggestion-explain"])
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        try await requireDraft(draft, composer: composer)
        evidence("01-portrait-draft")

        // Rotate the real app with a draft. The title, editor and controls must
        // remain usable; a screenshot or orientation enum alone is insufficient.
        try await rotate(to: .landscapeLeft, app: app)
        try requireOnScreen(newChat, in: app, minimum: 43.5)
        try requireOnScreen(composer, in: app)
        try await requireDraft(draft, composer: composer)
        if UIDevice.current.userInterfaceIdiom == .pad {
            try requireOnScreen(app.buttons["native-chat-provider-settings"], in: app, minimum: 43.5)
            XCTAssertFalse(app.buttons["native-chat-navigation"].exists, "Wide iPad must use its native sidebar, not an extra drawer")
        }
        evidence("02-landscape-draft")
        try await rotate(to: .portrait, app: app)
        try await requireDraft(draft, composer: composer)

        let drawer = app.buttons["native-chat-navigation"]
        if drawer.exists {
            try tap(drawer)
            try tap(app.buttons["native-chat-sidebar-chat"])
            XCTAssertTrue(app.buttons["native-chat-sidebar-chat"].waitForNonExistence(timeout: 8))
            try await requireDraft(draft, composer: composer)
        } else {
            try tap(app.buttons["native-chat-sidebar-chat"])
            try await requireDraft(draft, composer: composer)
        }

        try navigate("native-chat-provider-settings", in: app)
        let providerSheet = app.navigationBars["Custom model provider"]
        XCTAssertTrue(providerSheet.waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["HTTPS chat completions URL"].exists)
        XCTAssertTrue(app.textFields["Model ID"].exists)
        XCTAssertTrue(app.secureTextFields["Bearer key"].exists)
        try visibleButton("Cancel", in: app)
        XCTAssertTrue(providerSheet.waitForNonExistence(timeout: 10))
        try await requireDraft(draft, composer: composer)

        try navigate("native-chat-bridge", in: app)
        let localMCP = app.buttons["embedded-mcp-connect"]
        XCTAssertTrue(localMCP.waitForExistence(timeout: 10))
        try tap(app.buttons["Open external HTTPS Bridge settings"])
        let externalAddress = app.textFields["https://bridge.example/mcp"]
        XCTAssertTrue(externalAddress.waitForExistence(timeout: 10))
        XCTAssertTrue(app.secureTextFields["Bridge access token"].exists)
        XCTAssertTrue(app.buttons["Connect and list tools"].exists)
        // Do not contact an external service; this gate tests native sheet entry
        // and return. The separate bundled MCP scenario owns actual local calls.
        evidence("03-optional-external-bridge-settings")
        try visibleButton("Done", in: app)
        XCTAssertTrue(externalAddress.waitForNonExistence(timeout: 10))
        XCTAssertTrue(localMCP.wait(for: \.isHittable, toEqual: true, timeout: 10))
        try visibleButton("Done", in: app)
        XCTAssertTrue(localMCP.waitForNonExistence(timeout: 10))
        try await requireDraft(draft, composer: composer)

        try navigate("native-chat-connection", in: app)
        XCTAssertTrue(app.navigationBars["On-device Harness"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["embedded-runtime-identity"].waitForExistence(timeout: 10))
        try tap(app.buttons["embedded-stop"])
        let start = app.buttons["embedded-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 30), "Stopping must reach a real restartable native state")
        XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["embedded-startup-status"].exists)
        XCTAssertTrue(app.staticTexts["The Harness runs on this device. Model providers are configured separately."].exists)
        XCTAssertEqual(start.label, "Start on-device Harness")
        XCTAssertFalse(app.buttons["Connect runtime"].exists)
        XCTAssertFalse(app.buttons["Start Workspace"].exists)
        XCTAssertFalse(app.textFields.firstMatch.exists, "The terminal-styled status must not expose a command field")
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        XCTAssertFalse(app.textViews.firstMatch.exists, "The stopped screen must not expose an editable terminal")
        XCTAssertFalse(app.webViews.firstMatch.exists)
        evidence("04-stopped-no-shell")

        try tap(start)
        XCTAssertTrue(composer.waitForExistence(timeout: 180), "Restart must reauthenticate the actual bundled guest")
        XCTAssertNotEqual(composer.value as? String, draft, "The terminated guest's draft must not reappear on restart")
        XCTAssertFalse(app.webViews.firstMatch.exists)
        XCTAssertFalse(app.buttons["Connect runtime"].exists)
        evidence("05-restarted-local-chat")
    }

    func testEmbeddedLargeTextUsesAccessibleLayout() throws {
        continueAfterFailure = false
        executionTimeAllowance = 7 * 60
        let app = XCUIApplication()
        let composer = try launch(app)
        // The runner sets and reads back the simulator's SYSTEM content size.
        // Independently require the real accessibility-size header layout;
        // the test does not install an app launch-argument rendering override.
        let smallOnlyCaption = app.staticTexts["Chat workspace"]
        XCTAssertFalse(smallOnlyCaption.exists, "This test must run with a system accessibility text size")
        let title = app.staticTexts["OpenMind"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(app.frame.contains(title.frame))
        XCTAssertFalse(title.frame.isEmpty)
        let newChat = app.buttons["native-chat-new"]
        try requireOnScreen(newChat, in: app, minimum: 43.5)
        XCTAssertEqual(newChat.label, "New chat", "The large-text icon-only control must keep its accessible action name")
        try requireOnScreen(composer, in: app)
        XCTAssertEqual(composer.label, "Message composer")
        let status = app.staticTexts["native-chat-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue([
            "Connected. Choose a model provider.",
            "Connected. No model is configured. Add a custom API or configure a provider on your runtime."
        ].contains(status.label), "The actual connection status must retain its full accessible label")
        XCTAssertTrue(app.frame.contains(status.frame))
        XCTAssertGreaterThanOrEqual(status.frame.height, 44, "The readable status must scale at the maximum system text size")
        evidence("06-system-large-chat")
        try audit(app, screen: "chat")

        try navigate("native-chat-connection", in: app)
        XCTAssertTrue(app.navigationBars["On-device Harness"].waitForExistence(timeout: 12))
        let identity = app.staticTexts["embedded-runtime-identity"]
        XCTAssertTrue(identity.waitForExistence(timeout: 12))
        XCTAssertFalse(identity.frame.isEmpty)
        XCTAssertTrue(identity.frame.intersects(app.frame))
        let done = app.buttons["Done"]
        // The system toolbar hit target was only 36pt on both devices at
        // maximum Dynamic Type. The new action must exceed an unscaled 44pt
        // button, stay fully visible, and dismiss through a real native tap.
        try requireOnScreen(done, in: app, minimum: 50)
        XCTAssertEqual(done.label, "Done")
        if UIDevice.current.userInterfaceIdiom == .pad {
            let navigation = app.navigationBars["On-device Harness"]
            XCTAssertGreaterThanOrEqual(navigation.frame.width, app.frame.width * 0.85,
                "Maximum-text iPad must use the full presentation, not a compact form sheet")
            let localOnly = app.staticTexts["embedded-local-only"]
            try requireOnScreen(localOnly, in: app)
            XCTAssertEqual(localOnly.label, "No external Harness host is required.")
            XCTAssertLessThanOrEqual(localOnly.frame.maxY, done.frame.minY,
                "The full explanation must fit above the pinned Done button")
        }
        evidence("07-system-large-harness-settings")
        try audit(app, screen: "harness")
        try visibleButton("Done", in: app)
        XCTAssertTrue(identity.waitForNonExistence(timeout: 10))
        try requireOnScreen(composer, in: app)
    }

    private func audit(_ app: XCUIApplication, screen: String) throws {
        guard #available(iOS 17.0, *) else {
            XCTFail("An iOS simulator with Apple's XCTest Accessibility Audit is required for this lane")
            throw LayoutFailure.unsupportedAudit
        }
        // The handler adds diagnostics only. Returning false for every finding
        // preserves Apple's exact audit and does not treat any finding as passed.
        var index = 0
        try app.performAccessibilityAudit(for: [.dynamicType, .textClipped, .sufficientElementDescription]) { issue in
            index += 1
            if index <= 6 { self.attachAuditIssue(issue, screen: screen, index: index) }
            return false
        }
    }

    @available(iOS 17.0, *)
    private func attachAuditIssue(_ issue: XCUIAccessibilityAuditIssue, screen: String, index: Int) {
        // These two audit screens are synthetic empty chat and local runtime
        // info. Export no free-form Apple description, AX value or hierarchy:
        // only a fixed issue kind and public UI labels. Apple captures a
        // separate element crop where available; don't request a nested UI
        // automation call while the audit is invoking this failure handler.
        let labels: Set<String> = ["OpenMind", "OpenMind Harness", "Chat", "New chat",
            "Open navigation", "Workspace", "Connection", "Model provider", "MCP Bridge",
            "What can I help you build?", "Ask a question or bring work from your device.",
            "Plan a project", "Review some code", "Explain a concept", "Message composer",
            "Message", "Message OpenMind Harness…", "Model", "Select a model", "Add files",
            "Send message", "On-device Harness", "Bundled Harness", "Read-only workspace check",
            "Review workspace check", "Stop on-device Harness", "Workspace history", "Done",
            "No external Harness host is required.", "Connected. Choose a model provider.",
            "Connected. No model is configured. Add a custom API or configure a provider on your runtime.",
            "Reads one example included in the app. No personal file or model service is used."]
        let identifiers: Set<String> = ["native-chat-workspace", "native-chat-navigation",
            "native-chat-new", "native-chat-transcript", "native-chat-sidebar-chat",
            "native-chat-connection", "native-chat-provider-settings", "native-chat-bridge",
            "native-chat-status", "native-chat-composer", "native-chat-attach", "native-chat-model",
            "native-chat-send", "native-chat-suggestion-plan", "native-chat-suggestion-review",
            "native-chat-suggestion-explain", "embedded-runtime-identity",
            "embedded-review-workspace", "embedded-workspace-result", "embedded-stop",
            "embedded-open-history", "embedded-local-only"]
        let element = issue.element
        let rawLabel = element?.label ?? ""
        let rawID = element?.identifier ?? ""
        let label = labels.contains(rawLabel) ? rawLabel : "unlisted"
        let identifier = identifiers.contains(rawID) ? rawID : "unlisted"
        let kind: String
        switch issue.auditType {
        case .textClipped: kind = "Text clipped"
        case .dynamicType: kind = "Dynamic Type"
        case .sufficientElementDescription: kind = "Insufficient element description"
        default: kind = "Other Apple audit finding"
        }
        let attachment = XCTAttachment(string: "Apple audit: \(kind)\nScreen: \(screen)\n"
            + "Label: \(label)\nIdentifier: \(identifier)\n")
        let prefix = "Embedded-Audit-\(screen)-\(index)"
        attachment.name = prefix + "-issue"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
