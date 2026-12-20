import XCTest
import UIKit

final class WorkspaceTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func capture(_ name: String) {
        // Only disposable simulator fixture data appears in these captures.
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "OMH-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testFreshLaunchShowsOneWorkspaceAndNativeBridgeSettings() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["OpenMind"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Connect runtime"].exists)
        XCTAssertFalse(app.buttons["Connection"].exists, "Only the primary connection entry should show before setup")
        XCTAssertTrue(app.staticTexts["workspace-startup-status"].exists)
        capture("01-startup-terminal-panel")
        XCTAssertFalse(app.buttons["OpenCode"].exists)
        app.buttons["Bridge"].tap()
        XCTAssertTrue(app.navigationBars["MCP Bridge"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Connect and list tools"].exists)
        XCTAssertFalse(app.buttons["Review tool call"].exists, "A disconnected bridge must not offer calls")
        capture("02-bridge-disconnected")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["OpenMind"].waitForExistence(timeout: 5))
    }

    func testRejectsInsecureRuntimeURL() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["OpenMind"].waitForExistence(timeout: 30))
        if app.buttons["Connection"].exists { app.buttons["Connection"].tap() }
        else { app.buttons["Connect runtime"].tap() }
        let address = app.textFields["https://runtime.example"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        if let existing = address.value as? String, existing.hasPrefix("https://"), existing != "https://runtime.example" {
            address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        address.typeText("http://localhost")
        let token = app.secureTextFields["Runtime access token"]
        XCTAssertTrue(token.exists)
        token.tap()
        token.typeText(String(repeating: "a", count: 32))
        submitRuntime(app)
        XCTAssertTrue(app.staticTexts["Enter a root HTTPS address and its runtime token."].waitForExistence(timeout: 5))
        capture("03-insecure-url-rejected")
    }

    func testLiveOpenUIAttachmentMenu() {
        let app = XCUIApplication()
        let web = launchRuntime(app, inspectComposer: true)
        verifyAttachmentMenu(in: web, scenario: "first-connect")
        disconnectRuntimeAfterTest(app)
    }

    func testLiveOpenUIAttachmentMenuAfterExplicitConnect() {
        let app = XCUIApplication()
        _ = launchRuntime(app, inspectComposer: true)
        app.buttons["Connection"].tap()
        let disconnect = app.buttons["Disconnect"]
        XCTAssertTrue(disconnect.waitForExistence(timeout: 10))
        disconnect.tap()
        XCTAssertTrue(app.buttons["Connect runtime"].waitForExistence(timeout: 15))
        app.buttons["Connect runtime"].tap()
        fill(app.textFields["https://runtime.example"], "https://[::1]:4443")
        fill(app.secureTextFields["Runtime access token"], "runtime-simulator-fixture-not-a-secret")
        let connect = app.buttons["runtime-connect-submit"]
        XCTAssertTrue(connect.isHittable, "The visible Connect button must be reachable with the keyboard shown")
        connect.tap()
        XCTAssertTrue(app.navigationBars["Runtime connection"].waitForNonExistence(timeout: 15),
                      "Tapping Connect did not dismiss the connection form")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 15),
                      "The connection keyboard still covers the workspace")
        let status = app.staticTexts["workspace-startup-status"]
        let resolved = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false OR label == %@", "Runtime unavailable"), object: status)
        // The app bounds the document at 45s and then the render at 15s.
        // Observe the native gate instead of polling the hidden WebKit subtree.
        let outcome = XCTWaiter.wait(for: [resolved], timeout: 65)
        guard outcome == .completed, !status.exists else {
            capture("04-attachments-connect-button-startup-failure")
            let detail = app.staticTexts["workspace-startup-error"]
            XCTFail(detail.exists ? detail.label : "OpenUI did not finish startup after tapping Connect.")
            return
        }
        let web = app.webViews.firstMatch
        guard web.textViews["Message composer"].waitForExistence(timeout: 5) else {
            attachOpenUI(web)
            XCTFail("The real OpenUI composer did not appear after explicit Connect.")
            return
        }
        verifyAttachmentMenu(in: web, scenario: "connect-button")
    }

    func testLiveOpenUIAttachmentMenuAfterRelaunch() {
        let app = XCUIApplication()
        _ = launchRuntime(app, inspectComposer: true)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["OpenMind"].waitForExistence(timeout: 30))
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.textViews["Message composer"].waitForExistence(timeout: 30),
                      "Saved runtime did not open after app relaunch")
        verifyAttachmentMenu(in: web, scenario: "relaunch")
    }

    private func verifyAttachmentMenu(in web: XCUIElement, scenario: String) {
        // WKWebView may expose a real HTML summary as a disclosure or as an
        // "other" element. Find its accessible name without assuming a button role.
        let menu = web.descendants(matching: .any).matching(
            NSPredicate(format: "label IN %@", ["Add photos or files", "Add photos or files, +"])).firstMatch
        let found = menu.waitForExistence(timeout: 15)
        if !found { attachOpenUI(web) }
        XCTAssertTrue(found, "The named attachment disclosure was not exposed")
        XCTAssertTrue(menu.isHittable)
        if ["first-connect", "connect-button", "startup-retry"].contains(scenario), UIDevice.current.userInterfaceIdiom == .phone {
            // Exercise a single physical tap at the visible control's center.
            // The element action can focus this WebKit AX node without delivering a touch.
            let buttonFrame = menu.frame
            let webFrame = web.frame
            let center = CGPoint(x: buttonFrame.midX, y: buttonFrame.midY)
            XCTAssertTrue(webFrame.contains(center), "The attachment button center is outside the visible workspace")
            print("First attachment physical tap at \(center); button \(buttonFrame); workspace \(webFrame)")
            web.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                .withOffset(CGVector(dx: center.x - webFrame.minX, dy: center.y - webFrame.minY)).tap()
        } else {
            menu.tap()
        }
        let actions = ["Camera", "Photos", "Files"].map { web.buttons[$0] }
        if !actions[0].waitForExistence(timeout: 15) {
            capture("04-attachments-" + scenario + "-failure")
            let group = web.descendants(matching: .any).matching(identifier: "Add attachments").firstMatch
            print("Attachment menu group present: \(group.exists)")
            let probe = web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Simulator draft:")).firstMatch
            print("Attachment DOM probe: " + (probe.exists ? probe.label : "not exposed"))
            attachOpenUI(web)
        }
        for action in actions {
            XCTAssertTrue(action.exists, "Attachment menu did not show all three actions")
        }
        capture("04-attachments-" + scenario + "-open")
        menu.tap()
        XCTAssertTrue(actions[0].waitForNonExistence(timeout: 10))
        capture("05-attachments-" + scenario + "-closed")
    }

    func testLiveOpenUINavigationAndReconnect() {
        let app = XCUIApplication()
        let web = launchRuntime(app)
        let composer = web.textViews["Message composer"]
        web.buttons["Settings"].tap()
        XCTAssertTrue(web.staticTexts["Providers are configured on your OMH runtime, never in this browser. Keys stay on your server."].waitForExistence(timeout: 10))
        capture("06-OpenUI-settings")
        web.buttons["Done"].tap()

        let tabs = ["Workspace", "Agents", "Tasks", "Memory", "Workflows", "Plugins", "Logs", "Schedules", "Skills"]
        for (index, name) in tabs.enumerated() {
            openTab(name, in: web)
            let refresh = web.buttons["Refresh " + name]
            awaitElement(refresh, predicate: NSPredicate(format: "exists == true AND enabled == true"),
                         message: "The runtime did not populate " + name, web: web)
            XCTAssertFalse(web.staticTexts["Runtime unavailable"].exists)
            capture("07-tab-\(index + 1)-" + name)
            if name == "Workspace" {
                if !refresh.isHittable { web.swipeDown() }
                XCTAssertTrue(refresh.isHittable)
                refresh.tap()
                awaitElement(refresh, predicate: NSPredicate(format: "exists == true AND enabled == true"),
                             message: "Workspace did not recover from refresh", web: web)
                capture("08-workspace-refreshed")
            }
        }
        openTab("Chat", in: web)
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        capture("09-chat-tab")

        app.buttons["Connection"].tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["Connect runtime"].waitForExistence(timeout: 10))
        app.buttons["Connect runtime"].tap()
        fill(app.textFields["https://runtime.example"], "https://[::1]:4443")
        fill(app.secureTextFields["Runtime access token"], "runtime-simulator-fixture-not-a-secret")
        submitRuntime(app)
        let reconnectedWeb = app.webViews.firstMatch
        let reconnectedComposer = reconnectedWeb.textViews["Message composer"]
        XCTAssertTrue(reconnectedComposer.waitForExistence(timeout: 30), "OpenUI failed to reconnect")
        capture("10-runtime-reconnected")
        if UIDevice.current.userInterfaceIdiom == .pad { disconnectRuntimeAfterTest(app) }
    }

    func testLiveOpenUIPromptSuggestionAndNewChat() {
        let app = XCUIApplication()
        let reconnectedWeb = launchRuntime(app, inspectComposer: true)
        let reconnectedComposer = reconnectedWeb.textViews["Message composer"]
        let suggestion = reconnectedWeb.buttons["Plan a project"]
        XCTAssertTrue(suggestion.exists)
        if !suggestion.isHittable { reconnectedWeb.swipeUp() }
        XCTAssertTrue(suggestion.isHittable, "Suggestion is not reachable on the mobile layout")
        tapVisible(suggestion, in: reconnectedWeb, app: app)
        awaitComposer(reconnectedComposer, equals: "Plan a project", message: "Tapping the suggestion did not fill the composer", web: reconnectedWeb)
        capture("11-suggestion-draft")
        let newChat = reconnectedWeb.buttons.matching(NSPredicate(format: "label IN %@", ["+ New", "New chat"])).firstMatch
        XCTAssertTrue(newChat.exists)
        newChat.tap()
        awaitComposer(reconnectedComposer, equals: "Message OpenMind Harness…", message: "New chat did not clear the composer", web: reconnectedWeb)
        capture("12-new-chat")
        if UIDevice.current.userInterfaceIdiom == .pad { disconnectRuntimeAfterTest(app) }
    }

    @MainActor
    func testLiveOpenUIUsesPersonalModelProvider() async throws {
        let app = XCUIApplication()
        let session = UUID()
        app.launchArguments += ["-OMHInspectVisualParity", session.uuidString.lowercased()]
        let web = launchRuntime(app, inspectComposer: true)
        let motion = try await assertVisualParity(session, fields: ["palette=desktop", "chips=desktop"], animationField: "silver")
        capture("17-desktop-purple-palette-and-composer")
        app.buttons["Custom model provider"].tap()
        XCTAssertTrue(app.navigationBars["Custom model provider"].waitForExistence(timeout: 10))
        fill(app.textFields["HTTPS chat completions URL"], "https://[::1]:4445/v1/chat/completions")
        fill(app.textFields["Model ID"], "fixture/model")
        fill(app.secureTextFields["Bearer key"], "personal-provider-fixture-key")
        let save = app.buttons["Save provider"]
        if !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isHittable, "Could not reach Save provider")
        save.tap()
        XCTAssertTrue(app.navigationBars["Custom model provider"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        let model = web.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Model")).firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 15))
        model.tap()
        let custom = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Custom API")).firstMatch
        XCTAssertTrue(custom.waitForExistence(timeout: 15), "Configured custom API option did not appear")
        custom.tap()
        let composer = web.textViews["Message composer"]
        XCTAssertTrue(composer.isHittable)
        composer.tap()
        // The tapped composer is the focused descendant. Deliver real keyboard
        // input without re-resolving its WebKit AX node during the keyboard transition.
        app.typeText("Verify the custom API")
        awaitComposer(composer, equals: "Verify the custom API", message: "The request was not entered verbatim", web: web)
        let send = web.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send")).firstMatch
        if !send.isHittable { web.swipeUp() }
        XCTAssertTrue(send.isHittable, "Could not reach Send in the model test")
        send.tap()
        _ = try await assertVisualParity(session, fields: ["palette=desktop"], animationField: "thinking", motion: motion)
        capture("18-purple-chrome-thinking")
        let (_, released) = try await visualFixture(session, "release", method: "POST")
        guard released == 204 else { throw VisualFixtureFailure.status(released) }
        let answer = web.staticTexts["Custom HTTPS model replied."]
        XCTAssertTrue(answer.waitForExistence(timeout: 30), "Custom model did not return a visible reply")
        _ = try await assertVisualParity(session, fields: ["palette=desktop", "silver=" + motion, "observed-thinking=true"],
                                         animationField: "reply", motion: motion)
        capture("19-desktop-purple-reply-and-silver-composer")
        app.buttons["Custom model provider"].tap()
        let remove = app.buttons["Remove provider"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        remove.tap()
        XCTAssertTrue(app.navigationBars["Custom model provider"].waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testStartupFailureAndRetryWaitForMountedOpenUI() async throws {
        let app = XCUIApplication()
        app.launchArguments.append("-OMHInspectSimulatorComposer")
        app.launch()
        XCTAssertTrue(app.navigationBars["OpenMind"].waitForExistence(timeout: 30))
        if app.buttons["Connection"].exists {
            app.buttons["Connection"].tap()
            let disconnect = app.buttons["Disconnect"]
            XCTAssertTrue(disconnect.waitForExistence(timeout: 10))
            disconnect.tap()
        }
        let setup = app.buttons["Connect runtime"]
        XCTAssertTrue(setup.waitForExistence(timeout: 15))
        setup.tap()
        fill(app.textFields["https://runtime.example"], "https://[::1]:4446")
        fill(app.secureTextFields["Runtime access token"], "runtime-simulator-fixture-not-a-secret")
        submitRuntime(app)
        XCTAssertTrue(app.navigationBars["Runtime connection"].waitForNonExistence(timeout: 15))

        let status = app.staticTexts["workspace-startup-status"]
        let error = app.staticTexts["workspace-startup-error"]
        let composer = app.webViews.firstMatch.textViews["Message composer"]
        XCTAssertTrue(error.waitForExistence(timeout: 10), "An HTTP failure needs a persistent recovery screen")
        XCTAssertEqual(status.label, "Runtime unavailable")
        XCTAssertTrue(error.label.contains("HTTP 503"))
        XCTAssertFalse(composer.exists)
        XCTAssertFalse(app.alerts.firstMatch.exists, "The failure is a persistent screen, not a dismissible alert")
        XCTAssertTrue(app.buttons["Edit connection"].exists)
        capture("startup-https-failure")

        app.buttons["Retry"].tap()
        try await startupFixture("loaded") // The HTML load event fired, but the production module is still held.
        XCTAssertTrue(status.waitForExistence(timeout: 5), "The native loading status must remain accessible")
        XCTAssertEqual(status.label, "Opening the trusted HTTPS workspace…")
        XCTAssertFalse(error.exists)
        XCTAssertFalse(composer.exists)
        capture("startup-openui-not-yet-mounted")
        try await startupFixture("release")

        // A WebKit AX element is not proof that the native opening panel
        // has retired. Synchronize on the native transition before tapping.
        guard status.waitForNonExistence(timeout: 15) else {
            capture("startup-terminal-still-visible")
            XCTFail("The opening terminal must disappear after OpenUI mounts; status: " + status.label)
            return
        }
        XCTAssertTrue(composer.waitForExistence(timeout: 5), "The real OpenUI composer did not appear after mount")
        XCTAssertTrue(composer.isHittable, "The mounted composer must receive user input")
        XCTAssertFalse(error.exists)
        capture("startup-openui-ready")
        verifyAttachmentMenu(in: app.webViews.firstMatch, scenario: "startup-retry")
        app.buttons["Connection"].tap()
        let disconnect = app.buttons["Disconnect"]
        XCTAssertTrue(disconnect.waitForExistence(timeout: 10))
        disconnect.tap()
        XCTAssertTrue(setup.waitForExistence(timeout: 10))
    }

    private func startupFixture(_ path: String) async throws {
        var request = URLRequest(url: URL(string: "https://[::1]:4446/__omh_startup_" + path)!)
        request.timeoutInterval = 10
        let fixtureAuthorization = Data("omh:runtime-simulator-fixture-not-a-secret".utf8).base64EncodedString()
        request.setValue("Basic " + fixtureAuthorization, forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204, "Startup fixture did not complete " + path)
    }

    private enum VisualFixtureFailure: LocalizedError {
        case status(Int)
        case missing([String], String)

        var errorDescription: String? {
            switch self {
            case .status(let code): return "HTTPS visual fixture returned \(code)"
            case .missing(let fields, let observed): return "Expected \(fields.joined(separator: ", ")); observed \(observed)"
            }
        }
    }

    private func visualFixture(_ session: UUID, _ action: String, method: String = "GET") async throws -> (Data, Int) {
        // Simulator-only fixture token, not the provider Bearer or an account credential.
        let url = URL(string: "https://[::1]:4443/__omh_visual/" + session.uuidString.lowercased() + "/" + action)!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.httpMethod = method
        let authorization = Data("omh:runtime-simulator-fixture-not-a-secret".utf8).base64EncodedString()
        request.setValue("Basic " + authorization, forHTTPHeaderField: "Authorization")
        let (body, response) = try await URLSession.shared.data(for: request)
        return (body, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    @MainActor
    private func assertVisualParity(_ session: UUID, fields: [String], animationField: String,
                                    motion: String? = nil) async throws -> String {
        let expectedMotion = motion ?? (UIAccessibility.isReduceMotionEnabled ? "static" : "animated")
        let expectedFields = fields + [animationField + "=" + expectedMotion,
                                       expectedMotion == "static" ? "motion=reduced" : "motion=full"]
        let prefix = "Visual parity: "
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var observed = "no visual report"
        repeat {
            let (body, status) = try await visualFixture(session, "snapshot")
            guard status == 200 || status == 204 else { throw VisualFixtureFailure.status(status) }
            if status == 200, let report = String(data: body, encoding: .utf8), report.hasPrefix(prefix) {
                observed = report
                let tokens = Set(String(report.dropFirst(prefix.count)).components(separatedBy: "; "))
                if expectedFields.allSatisfy(tokens.contains) { return expectedMotion }
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        capture("visual-parity-\(animationField)-failure")
        throw VisualFixtureFailure.missing(expectedFields, observed)
    }

    private func launchRuntime(_ app: XCUIApplication, inspectComposer: Bool = false) -> XCUIElement {
        if inspectComposer { app.launchArguments.append("-OMHInspectSimulatorComposer") }
        app.launch()
        XCTAssertTrue(app.navigationBars["OpenMind"].waitForExistence(timeout: 30))
        let web = app.webViews.firstMatch
        let connect = app.buttons["Connect runtime"]
        if connect.exists {
            connect.tap()
            fill(app.textFields["https://runtime.example"], "https://[::1]:4443")
            fill(app.secureTextFields["Runtime access token"], "runtime-simulator-fixture-not-a-secret")
            submitRuntime(app)
            let reason = app.staticTexts["runtime-connect-error"]
            XCTAssertTrue(app.navigationBars["Runtime connection"].waitForNonExistence(timeout: 15),
                          reason.exists ? reason.label : "The connection form did not dismiss")
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 15), "The connection keyboard still covers the workspace")
        XCTAssertTrue(web.waitForExistence(timeout: 30), "The OpenUI WKWebView did not show up")
        let headingReady = web.staticTexts["What can I help you build?"].waitForExistence(timeout: 30)
        if !headingReady { attachOpenUI(web) }
        XCTAssertTrue(headingReady, "OpenUI loaded without its workspace heading")
        XCTAssertTrue(web.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send")).firstMatch.exists)
        XCTAssertTrue(web.textViews["Message composer"].exists)
        XCTAssertFalse(web.buttons["Connect"].exists, "The desktop dashboard login must not be shown")
        XCTAssertFalse(web.buttons["OpenCode"].exists)
        return web
    }

    func testLiveBridgeDenialApprovalAndReconnect() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Bridge"].tap()
        XCTAssertTrue(app.navigationBars["MCP Bridge"].waitForExistence(timeout: 10))
        fill(app.textFields["https://bridge.example/mcp"], "https://[::1]:4444/mcp")
        fill(app.secureTextFields["Bridge access token"], "bridge-simulator-fixture-not-a-secret")
        let go = app.keyboards.buttons["Go"]
        if go.isHittable { go.tap() }
        else { app.buttons["Connect and list tools"].tap() }
        let review = app.buttons["Review tool call"]
        XCTAssertTrue(review.waitForExistence(timeout: 30), "HTTPS initialization or tool discovery failed")
        if !review.isHittable { app.swipeUp() }
        review.tap()
        let approval = app.alerts["Allow this read-only call?"]
        XCTAssertTrue(approval.waitForExistence(timeout: 10))
        XCTAssertTrue(approval.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "omjb_status")).firstMatch.exists)
        capture("13-bridge-approval")
        approval.buttons["Deny"].tap()
        XCTAssertTrue(app.staticTexts["Denied. No call sent."].waitForExistence(timeout: 10))
        capture("14-bridge-denied")

        review.tap()
        XCTAssertTrue(approval.waitForExistence(timeout: 10))
        approval.buttons["Allow once"].tap()
        let result = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "read_only", "observations")).firstMatch
        let resultReady = result.waitForExistence(timeout: 30)
        if !resultReady { capture("15-bridge-call-failure") }
        XCTAssertTrue(resultReady, "Expected the actual SQLite read-only result on screen")
        capture("15-bridge-result")
        let disconnect = app.buttons["Disconnect"]
        if !disconnect.isHittable { app.swipeDown() }
        disconnect.tap()
        let connect = app.buttons["Connect and list tools"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        XCTAssertFalse(review.exists)
        if !connect.isHittable { app.swipeDown() }
        XCTAssertTrue(connect.isHittable, "Reconnect button is not reachable")
        connect.tap()
        let reconnected = review.waitForExistence(timeout: 30)
        if !reconnected { attachOpenUI(app) }
        XCTAssertTrue(reconnected, "Stored credential did not reconnect to the bridge")
        capture("16-bridge-reconnected")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["OpenMind"].waitForExistence(timeout: 10))
    }

    private func awaitComposer(_ element: XCUIElement, equals expected: String, message: String, web: XCUIElement) {
        // Query the bridged Swift value directly. WebKit's accessibility snapshot
        // can settle after an XCTest predicate's internal snapshot expires.
        let deadline = ProcessInfo.processInfo.systemUptime + 25
        var value: String?
        repeat {
            value = element.value as? String
            if value == expected { return }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        } while ProcessInfo.processInfo.systemUptime < deadline
        let probe = web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Simulator draft:")).firstMatch
        print("Composer DOM probe: " + (probe.exists ? probe.label : "not exposed"))
        attachOpenUI(web)
        XCTAssertEqual(value, expected, message)
    }

    private func awaitElement(_ element: XCUIElement, predicate: NSPredicate, message: String, web: XCUIElement) {
        let waiter = XCTNSPredicateExpectation(predicate: predicate, object: element)
        // The read-only state GET has at most two 12-second attempts.
        let result = XCTWaiter.wait(for: [waiter], timeout: 30)
        if result != .completed {
            attachOpenUI(web)
        }
        XCTAssertEqual(result, .completed, message)
    }

    private func attachOpenUI(_ web: XCUIElement) {
        // These tests only use a disposable runtime with synthetic records and no provider keys.
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screen.name = "OpenUI simulator at failure"
        screen.lifetime = .keepAlways
        add(screen)
        let hierarchy = web.debugDescription
        print("OpenUI accessibility tree at failure:\n" + hierarchy)
        let snapshot = XCTAttachment(string: hierarchy)
        snapshot.name = "OpenUI accessibility tree at failure"
        snapshot.lifetime = .keepAlways
        add(snapshot)
    }

    private func disconnectRuntimeAfterTest(_ app: XCUIApplication) {
        // Close the live WKWebView through the ordinary UI before the next
        // launch. The independent relaunch test still exercises a live runtime.
        app.buttons["Connection"].tap()
        let disconnect = app.buttons["Disconnect"]
        XCTAssertTrue(disconnect.waitForExistence(timeout: 10))
        disconnect.tap()
        XCTAssertTrue(app.buttons["Connect runtime"].waitForExistence(timeout: 15))
    }

    private func openTab(_ name: String, in web: XCUIElement) {
        let tab = web.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        if tab.isHittable {
            // Hittability already proves existence. Do not reacquire the iPad
            // WebKit snapshot merely to wait on an already reachable tab.
            tab.tap()
            return
        }
        let toggle = web.buttons["Toggle navigation"]
        XCTAssertTrue(toggle.isHittable, "No visible way to open " + name)
        toggle.tap()
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "Missing tab " + name)
        if !tab.isHittable { web.swipeUp() }
        tab.tap()
    }

    private func submitRuntime(_ app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let done = keyboard.buttons["Done"]
            XCTAssertTrue(done.waitForExistence(timeout: 10), "Expected Done on the runtime keyboard")
            done.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Done must dismiss the runtime keyboard")
            XCTAssertTrue(app.navigationBars["Runtime connection"].exists, "Done must not submit the connection")
        }
        let submit = app.buttons["runtime-connect-submit"]
        XCTAssertTrue(submit.isHittable, "Connect must be reachable after Done")
        submit.tap()
    }

    private func tapVisible(_ element: XCUIElement, in web: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(element.isHittable)
        let frame = element.frame
        XCTAssertTrue(web.frame.contains(CGPoint(x: frame.midX, y: frame.midY)))
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
    }

    private func fill(_ field: XCUIElement, _ text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
        if field.elementType == .textField {
            // A busy simulator can under-deliver synthesized key events. Finish
            // only a known prefix, then still require the complete exact URL.
            for _ in 0..<4 {
                guard let entered = field.value as? String, !entered.isEmpty,
                      entered != text, text.hasPrefix(entered) else { break }
                field.typeText(String(text.dropFirst(entered.count)))
            }
            XCTAssertEqual(field.value as? String, text, "The URL was not entered verbatim")
        }
    }
}
