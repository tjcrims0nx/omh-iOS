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

    private enum ActionFailure: Error { case notTappable, fixtureFailed, incorrectDraft, unexpectedRuntimeState, unstableLayout }

    private func press(_ el: XCUIElement, file: StaticString = #filePath, line: UInt = #line) throws {
        // XCTest's isHittable is true only for an existing, tappable element.
        // In the common ready case, a separate existence wait forces another
        // accessibility snapshot without adding a check. Keep the original
        // transition bounds for the not-yet-hittable case.
        guard el.isHittable ||
              (el.waitForExistence(timeout: 15) &&
               (el.isHittable || el.wait(for: \.isHittable, toEqual: true, timeout: 4))) else {
            // Capture the visible screen and numerical geometry, not accessible
            // field contents (which could contain user-entered text).
            photo("Failure-at-" + String(line))
            let frame = el.exists ? String(describing: el.frame) : "missing"
            let app = XCUIApplication()
            let modalCount = app.alerts.count
            let keyboard = app.keyboards.firstMatch
            let keyboardFrame = keyboard.exists ? String(describing: keyboard.frame) : "absent"
            XCTFail("Control is not tappable; frame=" + frame + ", screen=" + String(describing: app.frame)
                    + ", keyboard=" + keyboardFrame + ", modalCount=" + String(modalCount), file: file, line: line)
            throw ActionFailure.notTappable
        }
        el.tap()
    }

    private func type(_ el: XCUIElement, _ value: String, clear: Bool = false,
                      file: StaticString = #filePath, line: UInt = #line) throws {
        try press(el, file: file, line: line)
        if clear, let existing = el.value as? String, !existing.isEmpty, existing != el.placeholderValue {
            el.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        el.typeText(value)
    }

    private func submit(_ app: XCUIApplication, exactAddress: String? = nil,
                        file: StaticString = #filePath, line: UInt = #line) throws {
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            try press(keyboard.buttons["Done"])
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
            XCTAssertTrue(app.navigationBars["Runtime connection"].exists, "Done must dismiss, not connect")
        }
        if let exactAddress {
            let url = app.textFields["https://runtime.example"]
            // Check the real edited field after Done has settled the keyboard.
            // A wrong/stale address must not masquerade as a transport failure.
            let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", exactAddress),
                                                  object: url)
            guard XCTWaiter.wait(for: [value], timeout: 4) == .completed else {
                photo("Runtime-Address-Failure-at-" + String(line))
                XCTFail("The typed runtime address was not the exact intended HTTPS origin", file: file, line: line)
                throw ActionFailure.unexpectedRuntimeState
            }
        }
        try press(app.buttons["runtime-connect-submit"], file: file, line: line)
    }

    private func requireRejectedRuntime(_ app: XCUIApplication, file: StaticString = #filePath,
                                        line: UInt = #line) throws {
        let failure = app.staticTexts["workspace-startup-error"]
        let expected = "The runtime rejected this connection. Check its URL and access token."
        guard failure.waitForExistence(timeout: 35), failure.label == expected else {
            photo("Runtime-Authentication-Failure-at-" + String(line))
            let phase = !failure.exists ? "no failure state" :
                (failure.label == "The HTTPS request timed out." ? "transport timeout" : "different failure state")
            XCTFail("Expected an authenticated HTTP rejection from the fixture, not " + phase,
                    file: file, line: line)
            throw ActionFailure.unexpectedRuntimeState
        }
    }

    private func navigate(_ app: XCUIApplication, _ id: String) throws {
        let target = app.buttons[id]
        if !target.isHittable && !target.wait(for: \.isHittable, toEqual: true, timeout: 2) {
            let menu = app.buttons["native-chat-navigation"]
            try press(menu)
            XCTAssertTrue(app.staticTexts["Settings"].waitForExistence(timeout: 12))
        }
        try press(target)
    }

    private func cancelNewChat(_ app: XCUIApplication) throws {
        let alert = app.alerts["Start a new chat?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        XCTAssertTrue(alert.buttons["Discard chat and draft"].isHittable)
        try press(alert.buttons["Cancel"])
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
    }

    private func discardChat(_ app: XCUIApplication) throws {
        try press(app.buttons["native-chat-new"])
        let alert = app.alerts["Start a new chat?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        XCTAssertTrue(alert.buttons["Cancel"].isHittable)
        try press(alert.buttons["Discard chat and draft"])
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
    }

    // Keep the real current chat; do not seed or inspect test-only app state.
    private func keepChatAndStartNew(_ app: XCUIApplication) throws {
        try press(app.buttons["native-chat-new"])
        let alert = app.alerts["Start a new chat?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        try press(alert.buttons["Keep in history and start new"])
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
        let editor = app.textViews["native-chat-composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertTrue(editor.value == nil || editor.value as? String == "")
        XCTAssertFalse(app.buttons["Edit as draft"].exists)
    }

    private func historyRowOrder(_ older: XCUIElement, _ newer: XCUIElement,
                                 olderFirst: Bool, app: XCUIApplication) {
        XCTAssertTrue(older.waitForExistence(timeout: 10))
        XCTAssertTrue(newer.waitForExistence(timeout: 10))
        XCTAssertTrue(older.isHittable && newer.isHittable)
        XCTAssertTrue(app.frame.contains(older.frame) && app.frame.contains(newer.frame))
        if olderFirst { XCTAssertLessThan(older.frame.minY, newer.frame.minY) }
        else { XCTAssertGreaterThan(older.frame.minY, newer.frame.minY) }
    }

    // Runs within the real reduced-motion workspace journey. The two saved
    // conversations were generated by the already-required authenticated fixture
    // requests. There are no extra prompts or seeded/transient test-only rows.
    private func checkHistory(_ app: XCUIApplication) throws {
        let editor = app.textViews["native-chat-composer"]
        let motionPrompt = "Motion proof reduced"
        let cardPrompt = "Native card proof"
        let history = app.navigationBars["Chat history"]
        let motion = app.buttons[motionPrompt]
        let card = app.buttons[cardPrompt]
        try navigate(app, "native-chat-history")
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        historyRowOrder(motion, card, olderFirst: false, app: app)

        let search = app.searchFields.firstMatch
        if !search.isHittable {
            let lists = [app.collectionViews.firstMatch, app.tables.firstMatch, app.scrollViews.firstMatch]
            guard let list = lists.first(where: { $0.isHittable }) else {
                XCTFail("History list unavailable")
                throw ActionFailure.notTappable
            }
            list.swipeDown()
        }
        // A query that cannot occur in either fixed fixture proves a genuine
        // empty search result, not just a virtualized row disappearing.
        try type(search, "zzzzzzzz")
        XCTAssertEqual(search.value as? String, "zzzzzzzz")
        let none = app.staticTexts["No matching chats"]
        XCTAssertTrue(none.waitForExistence(timeout: 10))
        XCTAssertTrue(motion.waitForNonExistence(timeout: 10))
        XCTAssertTrue(card.waitForNonExistence(timeout: 10))

        // An assistant reply body (not its saved title) must match the search.
        try type(search, "ORBIT landed.", clear: true)
        XCTAssertTrue(none.waitForNonExistence(timeout: 10))
        XCTAssertTrue(motion.waitForExistence(timeout: 10))
        XCTAssertTrue(card.waitForNonExistence(timeout: 10))
        XCTAssertEqual(search.value as? String, "ORBIT landed.")
        XCTAssertTrue(motion.isHittable)
        let pin = app.buttons["Pin chat"]
        XCTAssertEqual(app.buttons.matching(identifier: "Pin chat").count, 1)
        photo("History-filtered-reply")
        try press(pin)
        XCTAssertTrue(app.buttons["Unpin chat"].waitForExistence(timeout: 8))

        // SwiftUI's native search Cancel clears the query. If Cancel is absent,
        // clear through the native field, not by mutating model/session state.
        let cancel = app.buttons["Cancel"]
        if cancel.isHittable {
            try press(cancel)
        } else {
            try press(search)
            search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "ORBIT landed.".count))
        }
        historyRowOrder(motion, card, olderFirst: true, app: app)
        XCTAssertTrue(app.buttons["Unpin chat"].exists)
        XCTAssertTrue(app.buttons["Pin chat"].exists)
        photo("History-pinned-order")

        try press(motion)
        XCTAssertTrue(history.waitForNonExistence(timeout: 10))
        let originalUser = app.staticTexts[motionPrompt]
        let originalReply = app.staticTexts["ORBIT landed."]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertTrue(editor.value == nil || editor.value as? String == "")
        XCTAssertTrue(originalUser.waitForExistence(timeout: 10))
        XCTAssertTrue(originalReply.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "native-chat-copy-reply-")).count, 1)
        let edit = app.buttons["Edit as draft"]
        if !edit.isHittable {
            try XCTUnwrap([app.scrollViews["native-chat-transcript"].firstMatch,
                           app.scrollViews.firstMatch].first(where: { $0.isHittable })).swipeDown()
        }
        try press(edit)
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(editor.value as? String, motionPrompt)
        if app.keyboards.firstMatch.exists {
            try press(app.buttons["native-chat-dismiss-keyboard"])
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        }
        XCTAssertEqual(editor.value as? String, motionPrompt, "Editing a saved message must preserve its exact text")
        XCTAssertTrue(edit.exists)
        XCTAssertFalse(edit.isEnabled, "A nonempty draft may not be overwritten by another Edit as draft")
        XCTAssertTrue(originalUser.exists && originalReply.exists, "Editing must leave the original transcript untouched")
        XCTAssertFalse(app.buttons["native-chat-stop"].exists, "Editing must not submit a request")
        photo("History-edit-draft")
        try discardChat(app)

        // Open the same still-pinned saved row again: the discarded draft did
        // not change the retained conversation or automatically create a reply.
        try navigate(app, "native-chat-history")
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        historyRowOrder(motion, card, olderFirst: true, app: app)
        try press(motion)
        XCTAssertTrue(history.waitForNonExistence(timeout: 10))
        XCTAssertTrue(originalUser.waitForExistence(timeout: 10))
        XCTAssertTrue(originalReply.waitForExistence(timeout: 10))
        XCTAssertTrue(editor.value == nil || editor.value as? String == "")
        XCTAssertFalse(app.buttons["native-chat-stop"].exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "native-chat-copy-reply-")).count, 1)
        photo("History-restored-original")
        try discardChat(app)
        print("Native workspace history search, pin/order, restore and non-sending edit verified")
    }

    // The two exact catalog rows must both be hittable, in observed screen
    // order, not simply present as sorted model-layer strings.
    private func pickerPair(_ app: XCUIApplication, first: String, second: String,
                            selected: String, prior: String?) throws {
        let picker = app.navigationBars["Choose model"]
        let top = app.buttons["personal-model-option-" + first]
        let bottom = app.buttons["personal-model-option-" + second]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        XCTAssertTrue(top.waitForExistence(timeout: 15))
        if !top.isHittable || !bottom.isHittable {
            // Compact presentation can cover the second row. Expand the
            // actual native sheet once, without selecting or replaying anything.
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.10)))
        }
        XCTAssertTrue(bottom.waitForExistence(timeout: 8))
        XCTAssertTrue(top.isHittable && bottom.isHittable)
        XCTAssertTrue(app.frame.contains(top.frame) && app.frame.contains(bottom.frame))
        XCTAssertLessThan(top.frame.minY, bottom.frame.minY)
        let chosen = app.buttons["personal-model-option-" + selected]
        XCTAssertEqual(chosen.value as? String, "Selected")
        if let prior {
            XCTAssertEqual(app.buttons["personal-model-option-" + prior].value as? String, "Recent")
        }
    }

    private func checkRecents(_ app: XCUIApplication) throws {
        let choose = app.buttons["native-chat-model"]
        let picker = app.navigationBars["Choose model"]
        let model = "fixture/model", other = "fixture/other"
        // Catalog's ordinary sorted order is model, other; marking other as a
        // favorite must visibly outrank the selected recent model.
        try pickerPair(app, first: model, second: other, selected: model, prior: nil)
        try press(app.buttons["Favorite " + other])
        XCTAssertTrue(app.buttons["Unfavorite " + other].waitForExistence(timeout: 8))
        XCTAssertTrue(picker.exists, "Favoriting must not choose another model")
        try pickerPair(app, first: other, second: model, selected: model, prior: nil)
        photo("Composer-favorite-precedes-recent")
        try press(app.buttons["Unfavorite " + other])
        XCTAssertTrue(app.buttons["Favorite " + other].waitForExistence(timeout: 8))
        try pickerPair(app, first: model, second: other, selected: model, prior: nil)

        try press(app.buttons["personal-model-option-" + other])
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10))
        XCTAssertTrue((choose.value as? String)?.contains(other) == true)
        try press(choose)
        try pickerPair(app, first: other, second: model, selected: other, prior: model)
        photo("Composer-recent-other-first")

        try press(app.buttons["personal-model-option-" + model])
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10))
        XCTAssertTrue((choose.value as? String)?.contains(model) == true)
        try press(choose)
        try pickerPair(app, first: model, second: other, selected: model, prior: other)
        photo("Composer-recent-model-first")
        // Leave the previously-required authenticated request on the original
        // fixture model. Do not submit any of the additional selected models.
        try press(app.buttons["personal-model-option-" + model])
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10))
        print("Native picker favorite precedence and recent order verified")
    }

    private func checkBridgeActivity(_ app: XCUIApplication) throws {
        let outcomes = ["Completed", "Approved once", "Denied", "Connected"]
        let labels = outcomes.map { app.staticTexts[$0] }
        // Activity follows the result in a virtualized SwiftUI Form. Scroll
        // only that form to find the real four-entry session receipt.
        let forms = [app.collectionViews.firstMatch, app.tables.firstMatch, app.scrollViews.firstMatch]
        guard let form = forms.first(where: { $0.isHittable }) else {
            XCTFail("Bridge activity list unavailable")
            throw ActionFailure.notTappable
        }
        for _ in 0..<4 {
            if labels.allSatisfy({ $0.isHittable && app.frame.contains($0.frame) }) { break }
            form.swipeUp()
        }
        for (index, label) in labels.enumerated() {
            XCTAssertTrue(label.waitForExistence(timeout: 8), outcomes[index] + " missing")
            XCTAssertTrue(label.isHittable && app.frame.contains(label.frame))
            XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", outcomes[index])).count, 1)
        }
        for index in 1..<labels.count {
            XCTAssertLessThan(labels[index - 1].frame.minY, labels[index].frame.minY,
                              "Rendered activities must be newest first")
        }
        // Associate allowed tool names with actual activity rows, not the
        // selected tool control or the result payload elsewhere in the form.
        for outcome in outcomes.prefix(3) {
            let row = app.cells.containing(.staticText, identifier: outcome).firstMatch
            XCTAssertTrue(row.exists, "Activity row missing for " + outcome)
            XCTAssertTrue(row.staticTexts["omjb_status"].exists)
        }
        let connected = app.cells.containing(.staticText, identifier: "Connected").firstMatch
        XCTAssertTrue(connected.exists)
        XCTAssertFalse(connected.staticTexts["omjb_status"].exists)
        photo("Bridge-activity-four-outcomes")
        print("Native Bridge activity rendered exact connected/denied/approved/completed outcomes")
    }

    private func signalFixture(_ path: String = "/__native/release", file: StaticString = #filePath,
                               line: UInt = #line) async throws {
        // This tells only the local test server to finish an already-received request.
        var request = URLRequest(url: try XCTUnwrap(URL(string: "https://[::1]:4445" + path)))
        request.httpMethod = "POST"
        request.setValue("Bearer personal-provider-fixture-key", forHTTPHeaderField: "Authorization")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var timeoutPolicy = FixtureObservationRetryPolicy(path: path, startedAt: ProcessInfo.processInfo.systemUptime)
        let deadline = timeoutPolicy.deadline
        let strictReceipt = path.hasPrefix("/__native/motion/") || path == "/__native/card/finish"
        let knownReasons: Set<String> = ["ok", "missing", "accepting", "closed", "expired",
                                          "pending", "unexpected-phase", "shutdown", "unarmed-close"]
        var conflicts: [String: Int] = [:]
        func conflictSummary() -> String {
            conflicts.keys.sorted().map { "\($0)=\(conflicts[$0] ?? 0)" }.joined(separator: ",")
        }
        @MainActor func fail(_ detail: String) -> ActionFailure {
            photo("Fixture-Failure-at-" + String(line))
            let app = XCUIApplication()
            let notice = app.staticTexts["native-chat-status"]
            // Only fixed classifications, never the response body, actual key or model text.
            let state: String
            if notice.exists && notice.label == "The runtime rejected this connection. Check its URL and access token." {
                state = "runtime authentication rejected"
            } else if notice.exists && notice.label.hasPrefix("The runtime could not complete the request") {
                state = "runtime HTTP rejection visible"
            } else if notice.exists && notice.label == "The HTTPS request timed out." {
                state = "runtime timeout visible"
            } else if notice.exists && notice.label == "Reply stopped." {
                state = "stopped visible"
            } else if app.descendants(matching: .any)["native-chat-thinking"].exists {
                state = "thinking visible"
            } else if app.descendants(matching: .any)["native-chat-streaming"].exists {
                state = "streaming visible"
            } else {
                state = "other or no runtime status visible"
            }
            XCTFail("Required authenticated fixture stage was not observed: " + detail
                    + "; observation timeout retries=\(timeoutPolicy.timeoutRetries)"
                    + "; 409 reasons=[" + conflictSummary() + "]; " + state, file: file, line: line)
            return .fixtureFailed
        }

        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { break }
            request.timeoutInterval = min(4, remaining)
            let response: URLResponse
            do {
                let (_, received) = try await session.data(for: request)
                response = received
            } catch {
                // A mutating POST may already have taken effect. Never replay it.
                // Only the exact waiting/cancelled observation paths are safe to
                // poll again after a timeout, within the original 18s deadline.
                if timeoutPolicy.shouldRetryTimeout(error, at: ProcessInfo.processInfo.systemUptime) {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    continue
                }
                let category = (error as? URLError)?.code == .timedOut ? "timeout" : "transport failure"
                throw fail(category)
            }
            guard let http = response as? HTTPURLResponse else { throw fail("non-HTTP response") }
            let header = http.value(forHTTPHeaderField: "X-OMH-Fixture-Status") ?? "unknown"
            let reason = knownReasons.contains(header) ? header : "unknown"
            if http.statusCode == 204 {
                guard !strictReceipt || reason == "ok" else { throw fail("invalid success receipt") }
                guard timeoutPolicy.hasTime(at: ProcessInfo.processInfo.systemUptime) else { throw fail("poll deadline after response") }
                return
            }
            guard http.statusCode == 409 else { throw fail("HTTP \(http.statusCode)") }
            conflicts[reason, default: 0] += 1
            if strictReceipt && !["missing", "accepting", "pending"].contains(reason) {
                throw fail("fixture returned a terminal or invalid receipt")
            }
            // Retry only the existing explicit pending/conflict response, not
            // the app's send/tap or an ambiguously delivered transport request.
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw fail("poll deadline")
    }

    private func sendFixturePrompt(_ prompt: String, in app: XCUIApplication, composer: XCUIElement,
                                   dismissKeyboardBeforeSend: Bool = false,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        try press(composer, file: file, line: line)
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: 10) else {
            photo("Send-Keyboard-Failure-at-" + String(line))
            XCTFail("The real native keyboard was not visible before typing", file: file, line: line)
            throw ActionFailure.incorrectDraft
        }
        composer.typeText(prompt)
        if dismissKeyboardBeforeSend {
            try press(app.buttons["native-chat-dismiss-keyboard"], file: file, line: line)
            guard keyboard.waitForNonExistence(timeout: 8), (composer.value as? String) == prompt else {
                photo("Custom-Ready-Failure-at-" + String(line))
                XCTFail("Dismissing the keyboard must preserve the exact custom-provider draft", file: file, line: line)
                throw ActionFailure.incorrectDraft
            }
        }
        let send = app.buttons["native-chat-send"]
        guard send.isEnabled || send.wait(for: \.isEnabled, toEqual: true, timeout: 5) else {
            photo("Send-Draft-Failure-at-" + String(line))
            XCTFail("The real Send control stayed disabled after typing", file: file, line: line)
            throw ActionFailure.incorrectDraft
        }
        try press(send, file: file, line: line)

        // Require both an exact committed user bubble and a cleared editor.
        // The independent TLS fixture also rejects any nonmatching prompt;
        // no test path rewrites or completes text for a user.
        let submitted = app.staticTexts.matching(NSPredicate(format: "label == %@", prompt)).firstMatch
        guard submitted.waitForExistence(timeout: 8), !submitted.frame.isEmpty,
              app.frame.intersects(submitted.frame) else {
            photo("Submitted-Draft-Failure-at-" + String(line))
            XCTFail("The exact typed prompt did not become a visible user message", file: file, line: line)
            throw ActionFailure.incorrectDraft
        }
        guard keyboard.waitForNonExistence(timeout: 8), composer.waitForExistence(timeout: 8),
              composer.value == nil || (composer.value as? String) == "" else {
            photo("Remaining-Draft-Failure-at-" + String(line))
            XCTFail("A submitted draft left unexpected text or editing state in the composer", file: file, line: line)
            throw ActionFailure.incorrectDraft
        }
    }

    private func checkStream(_ app: XCUIApplication, reduced: Bool) async throws {
        let mode = reduced ? "reduced" : "full"
        let path = "/__native/motion/" + mode
        let composer = app.textViews["native-chat-composer"]
        let replyCopies = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "native-chat-copy-reply-"))
        XCTAssertTrue(composer.waitForExistence(timeout: 30))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        XCTAssertFalse(app.alerts["Save Password?"].exists, "The token editor must not leave a Passwords sheet over chat")
        try press(app.buttons["native-chat-model"])
        try press(app.buttons["Ollama (local)"])
        try await NativeOrbEvidence.check(app, id: "native-orb-silver", name: mode + "-idle", reduced: reduced, in: self)
        try await NativeBackdropEvidence.check(app, reduced: reduced, in: self)
        try await NativeBackdropEvidence.checkTouch(app, reduced: reduced, in: self)
        try press(app.buttons["native-chat-suggestion-plan"])
        XCTAssertEqual(composer.value as? String, "Plan a project")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "The prompt suggestion retains its existing tap behavior")
        try discardChat(app)

        try sendFixturePrompt("Motion proof " + mode, in: app, composer: composer)
        try await signalFixture(path + "-complete/waiting")
        XCTAssertTrue(app.descendants(matching: .any)["native-chat-thinking"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["ORBIT"].exists)
        XCTAssertEqual(replyCopies.count, 0, "No copy action for an empty assistant placeholder or user message")
        try await NativeOrbEvidence.check(app, id: "native-orb-waiting", name: mode + "-thinking", reduced: reduced, in: self)
        photo(mode + "-thinking")
        try await signalFixture(path + "-complete/first")
        XCTAssertTrue(app.staticTexts["ORBIT"].waitForExistence(timeout: 10), "First token must be visible before completion")
        XCTAssertTrue(app.descendants(matching: .any)["native-chat-streaming"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["ORBIT landed."].exists)
        XCTAssertEqual(replyCopies.count, 0, "The active reply must not be offered as a complete copy")
        try await NativeOrbEvidence.check(app, id: "native-orb-response", name: mode + "-streaming", reduced: reduced, in: self)
        photo(mode + "-partial-reply")
        try await signalFixture(path + "-complete/finish")
        XCTAssertTrue(app.staticTexts["ORBIT landed."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["native-chat-reply-complete"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["native-chat-stop"].exists)
        try await NativeOrbEvidence.check(app, id: "native-orb-response", name: mode + "-completed", reduced: reduced, in: self)
        photo(mode + "-completed-reply")

        let copy = replyCopies.firstMatch
        guard copy.waitForExistence(timeout: 8), replyCopies.count == 1 else {
            photo(mode + "-copy-reply-missing")
            XCTFail("Exactly the completed assistant reply must expose Copy")
            throw ActionFailure.unexpectedRuntimeState
        }
        XCTAssertEqual(copy.label, "Copy reply")
        XCTAssertGreaterThanOrEqual(copy.frame.width, 44 - 0.000001)
        XCTAssertGreaterThanOrEqual(copy.frame.height, 44 - 0.000001)
        try press(copy)
        let confirmation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Copied"),
                                                      object: copy)
        guard await XCTWaiter.fulfillment(of: [confirmation], timeout: 4) == .completed else {
            photo(mode + "-copy-reply-feedback-failure")
            XCTFail("Copy must show its accessible confirmation")
            throw ActionFailure.unexpectedRuntimeState
        }
        XCTAssertEqual(copy.value as? String, "Copied")
        XCTAssertTrue(app.staticTexts["ORBIT landed."].exists, "Copy must leave the original response intact")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Copy must not focus the composer")
        XCTAssertTrue(composer.value == nil || (composer.value as? String) == "", "Copy must not alter the draft")
        XCTAssertFalse(app.buttons["native-chat-stop"].exists, "Copy must not start another model request")
        photo(mode + "-copied-reply")

        // Keep exactly one of the existing real completed chats for later
        // history coverage; full-motion and cancellation checks stay intact.
        if reduced { try keepChatAndStartNew(app) }
        else { try discardChat(app) }
        try sendFixturePrompt("Stop proof " + mode, in: app, composer: composer)
        try await signalFixture(path + "-stop/waiting")
        try await signalFixture(path + "-stop/first")
        XCTAssertTrue(app.staticTexts["ORBIT"].waitForExistence(timeout: 8))
        try await signalFixture(path + "-stop/arm")
        try press(app.buttons["native-chat-stop"])
        try await signalFixture(path + "-stop/cancelled")
        // A transport error can also leave a partial reply. Require the user
        // cancellation outcome as well as an independently observed disconnect.
        // SwiftUI Label can expose both Image and StaticText with this ID.
        // Assert the exact real status text, not the decorative icon.
        let stopped = app.staticTexts["native-chat-status"]
        guard stopped.waitForExistence(timeout: 8), stopped.label == "Reply stopped." else {
            photo(mode + "-stop-status-failure")
            XCTFail("A real Stop must produce the exact user-cancellation status")
            throw ActionFailure.unexpectedRuntimeState
        }
        XCTAssertTrue(app.descendants(matching: .any)["native-chat-incomplete"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["native-chat-reply-complete"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["native-chat-thinking"].exists)
        XCTAssertEqual(replyCopies.count, 0, "An interrupted reply is not a completed response")
        photo(mode + "-cancelled")
        try discardChat(app)
    }

    // SwiftUI Form virtualizes rows on the smaller iPad sheet. Exercise actual scrolling
    // within that sheet rather than swiping the app or reading a missing AX element.
    private func providerControl(_ element: XCUIElement, in app: XCUIApplication, towardTop: Bool,
                                 file: StaticString = #filePath, line: UInt = #line) throws -> XCUIElement {
        // A hittable control is already present; avoid a second AX query.
        if element.isHittable { return element }
        // Form is a collection view on modern iOS, and a table or scroll view on
        // older presentations. Never swipe a row whose identifier was inherited.
        let forms = [app.collectionViews["personal-provider-form"].firstMatch,
                     app.tables["personal-provider-form"].firstMatch,
                     app.scrollViews["personal-provider-form"].firstMatch]
        guard let form = forms.first(where: { $0.exists || $0.waitForExistence(timeout: 2) }),
              form.isHittable else {
            XCTFail("Models form is missing", file: file, line: line)
            throw ActionFailure.unexpectedRuntimeState
        }
        // Start in the likely direction, then sweep back from the edge. This is
        // bounded for both ends of the form, including a persisted scroll position.
        for returnToTop in [towardTop, !towardTop] {
            for _ in 0..<3 {
                if returnToTop { form.swipeDown() } else { form.swipeUp() }
                if element.isHittable { return element }
            }
        }
        photo("Provider-control-at-" + String(line))
        XCTFail("Required Models control is not visible after scrolling", file: file, line: line)
        throw ActionFailure.notTappable
    }

    private func dismissProviderKeyboard(_ app: XCUIApplication) throws {
        if app.keyboards.firstMatch.exists {
            try press(app.buttons["personal-key-done"])
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        }
    }

    private func modelID(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let field = try providerControl(app.textFields["personal-model-id"], in: app, towardTop: true, file: file, line: line)
        let text = try XCTUnwrap(field.value as? String, "Visible Model ID must expose its value", file: file, line: line)
        // UIKit reports the placeholder as the value of an empty text field.
        return text == field.placeholderValue ? "" : text
    }

    private func saveAccount(_ app: XCUIApplication, requireClearedModel: Bool = false) throws {
        let ready = app.staticTexts["personal-catalog-ready"]
        // Require actual discovery success before touching the keyboard: typing
        // the key must automatically load a catalog while editing.
        XCTAssertTrue(ready.waitForExistence(timeout: 20))
        try dismissProviderKeyboard(app)
        _ = try providerControl(ready, in: app, towardTop: false)
        XCTAssertTrue(ready.exists)
        XCTAssertFalse(app.buttons["personal-model-choices"].exists)
        if requireClearedModel {
            XCTAssertEqual(try modelID(app), "", "Changing the key must clear the prior model")
        }
        try press(try providerControl(app.buttons["Save provider"], in: app, towardTop: false))
        XCTAssertTrue(app.navigationBars["Models"].waitForNonExistence(timeout: 12))
    }

    // Stage labels contain no field values. If XCTest hangs in a native
    // action, the last PRE without a POST identifies that action by name.
    private func pickerStage(_ name: String, _ operation: () throws -> Void) rethrows {
        let started = ProcessInfo.processInfo.systemUptime
        print("Native picker PRE \(name)")
        var completed = false
        defer {
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            print("Native picker POST \(name) elapsed=\(elapsed) completed=\(completed)")
        }
        try operation()
        completed = true
    }

    func testAccountPickerFromStandaloneLaunch() throws {
        executionTimeAllowance = 18 * 60
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        pickerStage("launch") { app.launch() }
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Connect runtime"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Bridge"].isHittable)
        XCTAssertFalse(app.buttons["Custom model provider"].exists)
        XCTAssertFalse(app.buttons["Model"].exists)
        XCTAssertFalse(app.buttons["Models"].exists)
        XCTAssertFalse(app.buttons["native-chat-model"].exists)
        XCTAssertFalse(app.navigationBars["Choose model"].exists)
        photo("Composer-startup")
        try pickerStage("open-runtime-sheet") { try press(app.buttons["Connect runtime"]) }
        let runtimeSheet = app.navigationBars["Runtime connection"]
        XCTAssertTrue(runtimeSheet.waitForExistence(timeout: 12))
        XCTAssertTrue(app.textFields["https://runtime.example"].exists)
        XCTAssertFalse(app.buttons["Custom model provider"].exists)
        XCTAssertFalse(app.buttons["Model"].exists)
        XCTAssertFalse(app.buttons["Models"].exists)
        XCTAssertFalse(app.buttons["native-chat-model"].exists)
        XCTAssertFalse(app.navigationBars["Choose model"].exists)
        try pickerStage("runtime-url") {
            try type(app.textFields["https://runtime.example"], "https://[::1]:4443")
        }
        try pickerStage("runtime-token") {
            try type(app.secureTextFields["Runtime access token"], "runtime-simulator-fixture-not-a-secret")
        }
        try pickerStage("runtime-submit") { try submit(app, exactAddress: "https://[::1]:4443") }
        let choose = app.buttons["native-chat-model"]
        let picker = app.navigationBars["Choose model"]
        let composer = app.textViews["native-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 35))
        for account in ["first", "second"] {
            if account == "first" {
                try navigate(app, "native-chat-provider-settings")
            } else {
                try press(choose)
                try press(app.buttons["composer-model-settings"])
            }
            XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 12))
            if account == "first" {
                try pickerStage("first-provider-url") {
                    try type(app.textFields["HTTPS chat completions URL"], "https://[::1]:4445/picker/v1")
                }
                XCTAssertFalse(app.staticTexts["personal-catalog-ready"].exists)
            } else {
                XCTAssertEqual(try modelID(app), "first/model")
            }
            try pickerStage(account + "-provider-key") {
                try type(try providerControl(app.secureTextFields["Bearer key"], in: app, towardTop: true), account + "-fixture")
            }
            try pickerStage(account + "-provider-save") { try saveAccount(app, requireClearedModel: true) }
            XCTAssertTrue(choose.waitForExistence(timeout: 15))
            XCTAssertGreaterThanOrEqual(choose.frame.midY, composer.frame.maxY)
            XCTAssertGreaterThan(choose.frame.midX, app.buttons["native-chat-attach"].frame.midX)
            try press(choose)
            XCTAssertTrue(picker.waitForExistence(timeout: 10))
            let id = account + "/model"
            let row = app.buttons["personal-model-option-" + id]
            XCTAssertTrue(row.waitForExistence(timeout: 15))
            XCTAssertEqual(row.label, id)
            XCTAssertTrue(app.buttons["composer-model-settings"].isHittable)
            let favorite = app.buttons["Favorite " + id]
            XCTAssertTrue(favorite.waitForExistence(timeout: 8))
            if account == "first" {
                try press(favorite)
                XCTAssertTrue(app.buttons["Unfavorite " + id].waitForExistence(timeout: 8))
                XCTAssertTrue(picker.exists, "Favoriting must not select or send")
            }
            let other = account == "first" ? "second" : "first"
            XCTAssertFalse(app.buttons["personal-model-option-" + other + "/model"].exists)
            XCTAssertFalse(app.buttons["Unfavorite " + other + "/model"].exists)
            try press(row)
            XCTAssertTrue(picker.waitForNonExistence(timeout: 12))
            XCTAssertTrue((choose.value as? String)?.contains(id) == true)
            photo("Composer-picker-" + account)
        }
        try navigate(app, "native-chat-provider-settings")
        try press(app.buttons["Remove provider"])
        XCTAssertTrue(app.navigationBars["Models"].waitForNonExistence(timeout: 12))
        try navigate(app, "native-chat-connection")
        try press(app.buttons["Disconnect"])
        XCTAssertTrue(app.buttons["Connect runtime"].waitForExistence(timeout: 20))
    }

    func testNativeConnectionChatAndReadOnlyBridge() async throws {
        // The fixture deliberately holds multiple real network requests while
        // XCTest captures motion in both appearance modes. One normal launch on
        // a shared runner can take over a minute. Keep this single scenario bounded.
        executionTimeAllowance = 18 * 60
        let app = XCUIApplication()
        app.launchArguments = ["-OMHNativeMotionEvidence"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        XCTAssertTrue(app.buttons["Connect runtime"].waitForExistence(timeout: 15),
                      "Use a fresh simulator; do not erase a person's configuration to run this test")
        XCTAssertFalse(app.webViews.firstMatch.exists)
        XCTAssertFalse(app.textFields["https://runtime.example"].exists, "Remote setup must be explicitly opened")
        XCTAssertFalse(app.textViews["native-chat-composer"].exists, "A missing local runtime must not imply a ready workspace")
        let status = app.staticTexts["workspace-startup-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertEqual(status.label, "Local runtime not included in this preview.")
        let terminal = app.buttons["workspace-terminal-unavailable"]
        XCTAssertTrue(terminal.exists)
        XCTAssertFalse(terminal.isEnabled, "No terminal session exists in the standalone target")
        photo("01-terminal")
        try press(app.buttons["workspace-full-log"])
        let startupLog = app.staticTexts["workspace-startup-log-full"]
        XCTAssertTrue(startupLog.waitForExistence(timeout: 10))
        XCTAssertTrue(startupLog.label.contains("Local runtime and terminal are not bundled."))
        XCTAssertTrue(startupLog.label.contains("No saved remote connection."))
        XCTAssertFalse(startupLog.label.contains("authenticated"))
        try press(app.buttons["Done"])
        XCTAssertTrue(app.navigationBars["Startup log"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        try press(app.buttons["Connect runtime"])
        XCTAssertTrue(app.navigationBars["Runtime connection"].waitForExistence(timeout: 10))
        try press(app.buttons["Cancel"])
        XCTAssertTrue(app.navigationBars["Runtime connection"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["https://runtime.example"].exists)
        try press(app.buttons["Connect runtime"])
        let url = app.textFields["https://runtime.example"]
        let token = app.secureTextFields["Runtime access token"]
        try type(url, "http://localhost")
        try type(token, String(repeating: "a", count: 32))
        try submit(app)
        XCTAssertTrue(app.staticTexts["runtime-connect-error"].waitForExistence(timeout: 8))
        let fixtureAddress = "https://[::1]:4443"
        try type(url, fixtureAddress, clear: true)
        try submit(app, exactAddress: fixtureAddress)
        try requireRejectedRuntime(app)
        XCTAssertFalse(app.textViews["native-chat-composer"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        photo("02-authentication-rejected")
        try press(app.buttons["workspace-full-log"])
        XCTAssertTrue(startupLog.waitForExistence(timeout: 10))
        XCTAssertTrue(startupLog.label.contains("Remote runtime connection failed."))
        XCTAssertFalse(startupLog.label.contains(fixtureAddress))
        XCTAssertFalse(startupLog.label.contains(String(repeating: "a", count: 32)))
        try press(app.buttons["Done"])
        XCTAssertTrue(app.navigationBars["Startup log"].waitForNonExistence(timeout: 10))
        try press(app.buttons["Retry"])
        try requireRejectedRuntime(app)
        try press(app.buttons["Edit connection"])
        try type(token, "runtime-simulator-fixture-not-a-secret")
        try submit(app, exactAddress: fixtureAddress)
        let composer = app.textViews["native-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 30))
        XCTAssertFalse(app.webViews.firstMatch.exists, "Chat must not depend on a full-screen OR hidden web workspace")
        XCTAssertFalse(app.alerts["Save Password?"].exists, "A runtime token is not a Passwords login")
        photo("03-connected-chat")

        for (id, title) in [("review", "Review some code"), ("explain", "Explain a concept"), ("plan", "Plan a project")] {
            let suggestion = app.buttons["native-chat-suggestion-" + id]
            XCTAssertTrue(suggestion.waitForExistence(timeout: 8))
            // XCUI can report a 44-point frame as 43.99999999999997.
            XCTAssertGreaterThanOrEqual(suggestion.frame.height, 44 - 0.000001)
            XCTAssertGreaterThanOrEqual(suggestion.frame.width, 44 - 0.000001)
            try press(suggestion)
            XCTAssertEqual(composer.value as? String, title)
            XCTAssertFalse(app.keyboards.firstMatch.exists, "A suggestion should fill the composer without forcing keyboard focus")
        }
        try press(app.buttons["native-chat-new"])
        try cancelNewChat(app)
        XCTAssertEqual(composer.value as? String, "Plan a project", "Cancel must preserve the existing draft")

        // This is a separate real input path, not a dismissal workaround. The
        // header must remain reachable while the actual keyboard occupies space.
        // Tap in the blank trailing portion of the single-line editor. A
        // generic tap can insert text inside the suggestion on a narrow layout.
        XCTAssertTrue(composer.isHittable)
        composer.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(composer.value as? String, "Plan a project")
        composer.typeText(" mobile")
        let expectedDraft = "Plan a project mobile"
        let appended = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expectedDraft),
                                                 object: composer)
        guard await XCTWaiter.fulfillment(of: [appended], timeout: 8) == .completed else {
            photo("Composer-append-failed")
            // Only classify this fixed synthetic fixture. Never log composer contents.
            let actual = composer.value as? String ?? ""
            let mismatch = zip(actual.utf16, expectedDraft.utf16).prefix { $0.0 == $0.1 }.count
            let kind = actual == "Plan a project" ? "unchanged"
                : actual.utf16.count == expectedDraft.utf16.count ? "same-length mismatch" : "length mismatch"
            XCTFail("Appending to the suggestion must preserve the exact original and typed text (\(kind); actual UTF-16 length \(actual.utf16.count); shared prefix \(mismatch))")
            throw ActionFailure.incorrectDraft
        }
        let typed = try XCTUnwrap(composer.value as? String)
        XCTAssertEqual(typed, expectedDraft)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        photo("11-keyboard-and-header")
        try press(app.buttons["native-chat-new"])
        try cancelNewChat(app)
        XCTAssertEqual(composer.value as? String, typed, "Cancel after keyboard entry lost text")
        try discardChat(app)
        let afterDiscard = composer.value as? String
        XCTAssertTrue(afterDiscard?.isEmpty ?? true)
        if UIDevice.current.userInterfaceIdiom == .pad {
            try await NativeBackdropEvidence.checkLargePortraitCorner(app, reduced: false, in: self)
            XCUIDevice.shared.orientation = .landscapeLeft
            let landscapeBy = Date().addingTimeInterval(6)
            while app.frame.width <= app.frame.height && Date() < landscapeBy {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            XCTAssertGreaterThan(app.frame.width, app.frame.height)
            let providerSettings = app.buttons["native-chat-provider-settings"]
            let sidebarToggle = app.buttons["native-chat-sidebar-toggle"]
            XCTAssertTrue(providerSettings.waitForExistence(timeout: 10))
            XCTAssertTrue(sidebarToggle.waitForExistence(timeout: 10))
            photo("04-landscape-sidebar")

            // Wait for the requested sidebar state and three consecutive stable
            // layout readings. Do not gate stabilization on the expected width
            // gain: a stable but undersized composer must still fail below.
            func settledFrames(expanded: Bool, toggleMoved: (CGFloat) -> Bool) async throws
                -> (toggle: CGRect, editor: CGRect) {
                let deadline = Date().addingTimeInterval(6)
                var previous: (toggle: CGRect, editor: CGRect)?
                var consecutive = 0
                while Date() < deadline {
                    if sidebarToggle.exists, composer.exists,
                       providerSettings.exists == expanded,
                       sidebarToggle.label == (expanded ? "Hide sidebar" : "Show sidebar") {
                        let sample = (toggle: sidebarToggle.frame, editor: composer.frame)
                        if !sample.toggle.isEmpty, !sample.editor.isEmpty, toggleMoved(sample.toggle.minX) {
                            if let previous, previous.toggle == sample.toggle, previous.editor == sample.editor {
                                consecutive += 1
                            } else {
                                consecutive = 1
                            }
                            previous = sample
                            if consecutive == 3 { return sample }
                        } else {
                            previous = nil
                            consecutive = 0
                        }
                    } else {
                        previous = nil
                        consecutive = 0
                    }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                photo("Sidebar-layout-timeout")
                XCTFail("Sidebar and editor layout did not stabilize within 6 seconds")
                throw ActionFailure.unstableLayout
            }

            try press(app.buttons["native-chat-suggestion-plan"])
            let expanded = try await settledFrames(expanded: true, toggleMoved: { _ in true })
            let expandedX = expanded.toggle.minX
            let expandedEditor = expanded.editor
            XCTAssertGreaterThan(expandedEditor.width, 0)
            XCTAssertEqual(sidebarToggle.label, "Hide sidebar")
            try press(sidebarToggle)
            let collapsed = try await settledFrames(expanded: false, toggleMoved: { $0 < expandedX - 150 })
            XCTAssertFalse(providerSettings.exists)
            XCTAssertEqual(sidebarToggle.label, "Show sidebar")
            XCTAssertLessThan(collapsed.toggle.minX, expandedX - 150)
            let reclaimedWidth = expandedX - collapsed.toggle.minX
            XCTAssertGreaterThanOrEqual(collapsed.editor.width - expandedEditor.width, reclaimedWidth - 2,
                                        "The input field must gain the sidebar space, not just move sideways")
            XCTAssertTrue(app.frame.contains(collapsed.editor))
            XCTAssertEqual(composer.value as? String, "Plan a project")
            photo("14-sidebar-collapsed")

            try press(sidebarToggle)
            let reopened = try await settledFrames(expanded: true, toggleMoved: { abs($0 - expandedX) <= 1 })
            XCTAssertTrue(providerSettings.waitForExistence(timeout: 10))
            XCTAssertEqual(sidebarToggle.label, "Hide sidebar")
            XCTAssertEqual(reopened.toggle.minX, expandedX, accuracy: 1)
            XCTAssertEqual(reopened.editor.width, expandedEditor.width, accuracy: 2)
            XCTAssertEqual(composer.value as? String, "Plan a project")
            try discardChat(app)
        }
        try await checkStream(app, reduced: false)
        app.terminate()
        // Application-scoped override exercises the same no-motion rendering branch.
        // It is not proof that a user changed the OS Settings app.
        app.launchArguments = ["-OMHNativeMotionEvidence", "-OMHNativeReduceMotionEvidence"]
        app.launch()
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .portrait
            XCTAssertTrue(composer.waitForExistence(timeout: 30))
            try await NativeBackdropEvidence.checkLargePortraitCorner(app, reduced: true, in: self)
            XCUIDevice.shared.orientation = .landscapeLeft
            let landscapeBy = Date().addingTimeInterval(6)
            while app.frame.width <= app.frame.height && Date() < landscapeBy {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            XCTAssertGreaterThan(app.frame.width, app.frame.height)
        }
        try await checkStream(app, reduced: true)
        try sendFixturePrompt("Native card proof", in: app, composer: composer)
        let previewHeading = app.descendants(matching: .any)
            .matching(identifier: "native-chat-openui-preview-heading").firstMatch
        let settledHeading = app.descendants(matching: .any)
            .matching(identifier: "native-chat-openui-settled-heading").firstMatch
        let table = app.descendants(matching: .any)["native-chat-openui-table"]
        let receiving = app.descendants(matching: .any)["native-chat-streaming"]
        let completed = app.descendants(matching: .any)["native-chat-reply-complete"]
        let previewWaitStarted = ProcessInfo.processInfo.systemUptime
        guard previewHeading.waitForExistence(timeout: 15) else {
            // Diagnostic only. Do not resubmit, release the held stream,
            // alter the draft, or extend the existing 15-second UI gate.
            photo("Failure-card-preview")
            let status = app.staticTexts["native-chat-status"]
            let notice: String
            if !status.exists { notice = "none" }
            else if status.label == "The runtime rejected this connection. Check its URL and access token." {
                notice = "authentication-rejected"
            } else if status.label.hasPrefix("The runtime could not complete the request") {
                notice = "runtime-http-rejection"
            } else if status.label == "The HTTPS request timed out." {
                notice = "transport-timeout"
            } else if status.label == "Reply stopped." {
                notice = "stopped"
            } else { notice = "other" }
            let thinking = app.descendants(matching: .any)["native-chat-thinking"].exists
            XCTFail("A genuine native OpenUI heading must render before the fixture releases the held stream"
                    + "; waited=\(ProcessInfo.processInfo.systemUptime - previewWaitStarted)s"
                    + "; thinking=\(thinking); streaming=\(receiving.exists); completed=\(completed.exists)"
                    + "; stop-visible=\(app.buttons["native-chat-stop"].exists); status=\(notice)")
            throw ActionFailure.unexpectedRuntimeState
        }
        XCTAssertEqual(previewHeading.label, "Progress")
        XCTAssertFalse(previewHeading.frame.isEmpty, "The actual heading must be on screen before release")
        XCTAssertTrue(previewHeading.frame.intersects(app.frame))
        XCTAssertTrue(receiving.exists)
        XCTAssertTrue(app.buttons["native-chat-stop"].exists)
        XCTAssertFalse(completed.exists)
        XCTAssertFalse(settledHeading.exists)
        XCTAssertFalse(table.exists)
        XCTAssertFalse(app.staticTexts["Build"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        photo("12-held-native-openui-preview")
        try await signalFixture("/__native/card/finish")
        XCTAssertTrue(completed.waitForExistence(timeout: 15), "The real held reply must complete after the fixture releases it")
        XCTAssertTrue(settledHeading.waitForExistence(timeout: 8), "The native settled heading must be visible")
        XCTAssertEqual(settledHeading.label, "Progress")
        XCTAssertFalse(settledHeading.frame.isEmpty)
        XCTAssertTrue(settledHeading.frame.intersects(app.frame))
        XCTAssertTrue(table.waitForExistence(timeout: 15), "The completed canonical table must render as native content")
        XCTAssertTrue(previewHeading.waitForNonExistence(timeout: 8))
        XCTAssertFalse(receiving.exists)
        XCTAssertFalse(app.buttons["native-chat-stop"].exists)
        XCTAssertTrue(table.staticTexts["Task"].exists)
        XCTAssertTrue(table.staticTexts["Build"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        photo("09-native-openui-table")
        try keepChatAndStartNew(app)
        try pickerStage("workspace-history") { try checkHistory(app) }
        try navigate(app, "native-chat-provider-settings")
        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 8))
        try type(app.textFields["HTTPS chat completions URL"], "https://[::1]:4445/v1/chat/completions")
        XCTAssertFalse(app.buttons["personal-model-choices"].exists, "No results before a key is supplied")
        try type(app.secureTextFields["Bearer key"], "personal-provider-fixture-key")
        try saveAccount(app)
        try press(app.buttons["native-chat-model"])
        let picker = app.navigationBars["Choose model"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        let option = app.buttons["personal-model-option-fixture/model"]
        XCTAssertTrue(option.waitForExistence(timeout: 10))
        XCTAssertEqual(option.label, "fixture/model")
        XCTAssertTrue(app.buttons["personal-model-option-fixture/other"].exists)
        photo("15-provider-model-picker")
        try press(option)
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10))
        XCTAssertTrue((app.buttons["native-chat-model"].value as? String)?.contains("fixture/model") == true)
        try press(app.buttons["native-chat-model"])
        XCTAssertTrue(option.waitForExistence(timeout: 15))
        XCTAssertTrue(option.isHittable)
        XCTAssertTrue(app.frame.contains(option.frame))
        try pickerStage("workspace-model-order") { try checkRecents(app) }
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10))
        try sendFixturePrompt("Verify the custom API", in: app, composer: composer,
                              dismissKeyboardBeforeSend: true)
        XCTAssertTrue(app.buttons["native-chat-stop"].waitForExistence(timeout: 8))
        photo("05-waiting-for-model")
        try await signalFixture()
        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Custom HTTPS model replied.")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        photo("06-model-reply")

        try navigate(app, "native-chat-bridge")
        XCTAssertTrue(app.navigationBars["MCP Bridge"].waitForExistence(timeout: 10))
        try type(app.textFields["https://bridge.example/mcp"], "https://[::1]:4444/mcp")
        try type(app.secureTextFields["Bridge access token"], "bridge-simulator-fixture-not-a-secret")
        let go = app.keyboards.buttons["Go"]
        if go.isHittable { try press(go) } else { try press(app.buttons["Connect and list tools"]) }
        let review = app.buttons["Review tool call"]
        XCTAssertTrue(review.waitForExistence(timeout: 30))
        if !review.isHittable { app.swipeUp() }
        try press(review)
        let prompt = app.alerts["Allow this read-only call?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        photo("07-bridge-approval")
        try press(prompt.buttons["Deny"])
        XCTAssertTrue(app.staticTexts["Denied. No call sent."].waitForExistence(timeout: 8))
        try press(review)
        try press(prompt.buttons["Allow once"])
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "read_only", "observations")).firstMatch.waitForExistence(timeout: 30))
        photo("08-bridge-result")
        try pickerStage("workspace-bridge-activity") { try checkBridgeActivity(app) }
        try press(app.buttons["Done"])

        app.terminate()
        app.launch()
        XCTAssertTrue(composer.waitForExistence(timeout: 30), "A saved runtime must authenticate again, not open a web interface")
        XCTAssertFalse(app.webViews.firstMatch.exists)
        try navigate(app, "native-chat-provider-settings")
        let remove = app.buttons["Remove provider"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        XCTAssertTrue(remove.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.frame.contains(remove.frame), "Remove provider must stay fully onscreen after relaunch")
        _ = try providerControl(app.buttons["personal-model-discover"], in: app, towardTop: false)
        XCTAssertTrue(app.staticTexts["personal-catalog-ready"].waitForExistence(timeout: 15))
        XCTAssertEqual(try modelID(app), "fixture/model")
        try type(try providerControl(app.secureTextFields["Bearer key"], in: app, towardTop: true), "second-provider-fixture-key")
        try saveAccount(app, requireClearedModel: true)
        try press(app.buttons["native-chat-model"])
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        let replacement = app.buttons["personal-model-option-second/only"]
        XCTAssertTrue(replacement.waitForExistence(timeout: 15))
        XCTAssertFalse(option.exists)
        XCTAssertFalse(app.buttons["personal-model-option-fixture/other"].exists)
        try press(replacement)
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10))
        XCTAssertTrue((app.buttons["native-chat-model"].value as? String)?.contains("second/only") == true)
        try press(app.buttons["native-chat-model"])
        try press(app.buttons["composer-model-settings"])
        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 12))
        XCTAssertEqual(try modelID(app), "second/only")
        try press(remove)
        XCTAssertTrue(app.navigationBars["Models"].waitForNonExistence(timeout: 10))
        try press(app.buttons["native-chat-model"])
        XCTAssertFalse(replacement.exists)
        XCTAssertFalse(option.exists)
        try press(app.buttons["composer-model-settings"])
        XCTAssertFalse(app.buttons["Remove provider"].exists)
        try press(app.buttons["Cancel"])

        // A mistyped replacement for the SAME host must neither replace its valid
        // Keychain item nor silently switch back. Never inspect or log any token.
        for mustRelaunch in [true, false] {
            try navigate(app, "native-chat-connection")
            try type(app.secureTextFields["Runtime access token"], String(repeating: "b", count: 32))
            try submit(app, exactAddress: fixtureAddress)
            try requireRejectedRuntime(app)
            let saved = app.buttons["workspace-use-saved-runtime"]
            XCTAssertTrue(saved.waitForExistence(timeout: 8))
            XCTAssertFalse(composer.exists)
            if mustRelaunch {
                photo("10-rejected-replacement")
                app.terminate()
                app.launch()
            } else {
                // This must read the existing credential from Keychain, not a copy
                // from the previous application process, and authenticate again.
                try press(saved)
            }
            XCTAssertTrue(composer.waitForExistence(timeout: 30), "The existing saved connection was lost")
        }
        try navigate(app, "native-chat-connection")
        try press(app.buttons["Disconnect"])
        XCTAssertTrue(app.buttons["Connect runtime"].waitForExistence(timeout: 10))
        XCTAssertFalse(composer.exists)
    }
}
