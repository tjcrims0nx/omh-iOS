import UIKit
import XCTest
@testable import OpenMind

@MainActor
final class NativeComposerInputTests: XCTestCase {
    func testRealMarkedTextCommitsBeforeDraftSnapshotAndDoesNotReappear() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        let editor = UITextView(frame: CGRect(x: 0, y: 0, width: 250, height: 80))
        host.view.addSubview(editor)
        window.makeKeyAndVisible()
        defer {
            editor.resignFirstResponder()
            window.isHidden = true
            previous?.makeKey()
        }

        let input = NativeComposerInput()
        input.attach(editor)
        XCTAssertTrue(editor.becomeFirstResponder())
        input.beganEditing(editor)
        var draft = NativeComposerDraft()
        draft.replace(with: "Stop proof ")
        input.synchronize(to: draft)
        editor.setMarkedText("full", selectedRange: NSRange(location: 4, length: 0))
        XCTAssertNotNil(editor.markedTextRange, "This test must exercise UIKit's real marked-text API")
        XCTAssertTrue(input.acceptsChanges(from: editor, generation: draft.generation))
        input.synchronize(to: draft)
        XCTAssertEqual(editor.text, "Stop proof full", "A bound-view refresh must never replace the live composition")

        let submitted = input.finishEditing(fallback: draft)
        XCTAssertEqual(submitted, "Stop proof full", "Send must capture the editor, not an older bound fragment")
        XCTAssertNil(editor.markedTextRange)
        XCTAssertFalse(editor.isFirstResponder)
        XCTAssertFalse(input.acceptsChanges(from: editor, generation: draft.generation))
        XCTAssertFalse(input.endedEditing(editor, generation: draft.generation), "A late end-edit event must not repopulate the next draft")
        draft.replace(with: "")
        input.synchronize(to: draft)
        XCTAssertEqual(editor.text, "")
    }

    func testActiveDraftAndSelectionSurvivePassiveRedrawButNotExplicitReplacements() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        let editor = UITextView(frame: CGRect(x: 0, y: 0, width: 250, height: 80))
        host.view.addSubview(editor)
        window.makeKeyAndVisible()
        defer {
            editor.resignFirstResponder()
            window.isHidden = true
            previous?.makeKey()
        }

        let input = NativeComposerInput()
        input.attach(editor)
        var draft = NativeComposerDraft()
        draft.replace(with: "Plan a project")
        input.synchronize(to: draft)
        XCTAssertTrue(editor.becomeFirstResponder())
        input.beganEditing(editor)
        editor.insertText(" mobile")
        XCTAssertEqual(editor.text, "Plan a project mobile")
        XCTAssertNil(editor.markedTextRange)
        input.synchronize(to: draft) // parent still holds the original suggestion
        XCTAssertEqual(editor.text, "Plan a project mobile")
        editor.selectedRange = NSRange(location: 4, length: 3)
        editor.insertText(" 🧑🏽‍💻 e\u{301} ")
        let exact = "Plan 🧑🏽‍💻 e\u{301} project mobile"
        let selection = editor.selectedRange
        input.synchronize(to: draft)
        XCTAssertEqual(Array(editor.text.utf8), Array(exact.utf8))
        XCTAssertEqual(editor.selectedRange, selection)

        let previousDraft = draft
        draft.replace(with: "Review some code")
        XCTAssertFalse(input.acceptsChanges(from: editor, generation: draft.generation),
                       "A late callback must not write an old draft into a new one")
        input.synchronize(to: draft)
        XCTAssertEqual(editor.text, "Review some code")
        XCTAssertTrue(editor.isFirstResponder, "A suggestion must not dismiss the keyboard")
        input.synchronize(to: previousDraft)
        XCTAssertEqual(editor.text, "Review some code", "An older generation must not undo a replacement")

        editor.setMarkedText("!", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertNotNil(editor.markedTextRange)
        draft.replace(with: "")
        XCTAssertEqual(input.finishEditing(fallback: draft), "", "Discard/provider reset wins over stale marked input")
        XCTAssertEqual(editor.text, "")
        XCTAssertNil(editor.markedTextRange)
    }

    func testUnfocusedEditorDoesNotOverwriteAnUpdatedModelBeforeLayout() {
        let input = NativeComposerInput()
        let editor = UITextView()
        input.attach(editor)
        var draft = NativeComposerDraft()
        draft.replace(with: "Old text")
        input.synchronize(to: draft)
        draft.replace(with: "Plan a project")
        XCTAssertEqual(input.finishEditing(fallback: draft), "Plan a project")
        input.synchronize(to: draft)
        XCTAssertEqual(editor.text, "Plan a project")
    }
}
