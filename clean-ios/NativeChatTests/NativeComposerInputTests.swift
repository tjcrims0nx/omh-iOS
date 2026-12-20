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
        input.synchronize(to: "Stop proof ")
        editor.setMarkedText("full", selectedRange: NSRange(location: 4, length: 0))
        XCTAssertNotNil(editor.markedTextRange, "This test must exercise UIKit's real marked-text API")
        XCTAssertTrue(input.acceptsChanges(from: editor))
        input.synchronize(to: "Stop proof ")
        XCTAssertEqual(editor.text, "Stop proof full", "A bound-view refresh must never replace the live composition")

        let submitted = input.finishEditing(fallback: "Stop proof ")
        XCTAssertEqual(submitted, "Stop proof full", "Send must capture the editor, not an older bound fragment")
        XCTAssertNil(editor.markedTextRange)
        XCTAssertFalse(editor.isFirstResponder)
        XCTAssertFalse(input.acceptsChanges(from: editor))
        XCTAssertFalse(input.endedEditing(editor), "A late end-edit event must not repopulate the next draft")
        input.synchronize(to: "")
        XCTAssertEqual(editor.text, "")
    }

    func testUnfocusedEditorDoesNotOverwriteAnUpdatedModelBeforeLayout() {
        let input = NativeComposerInput()
        let editor = UITextView()
        input.attach(editor)
        input.synchronize(to: "Old text")
        XCTAssertEqual(input.finishEditing(fallback: "Plan a project"), "Plan a project")
        input.synchronize(to: "Plan a project")
        XCTAssertEqual(editor.text, "Plan a project")
    }
}
