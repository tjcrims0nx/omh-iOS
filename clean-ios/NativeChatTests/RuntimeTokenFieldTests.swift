import XCTest
import SwiftUI
import UIKit
@testable import OpenMind

@MainActor
final class RuntimeTokenFieldTests: XCTestCase {
    func testURLDonePreservesReplacementAndDoesNotSubmit() {
        var draft = ""
        let field = UITextField()
        let editor = RuntimeAddressField.Coordinator(address: Binding(get: { draft }, set: { draft = $0 }))
        field.text = "http://localhost"
        editor.edited(field)
        XCTAssertEqual(draft, "http://localhost")
        field.text = "https://[::1]:4443"
        XCTAssertFalse(editor.textFieldShouldReturn(field))
        XCTAssertEqual(draft, "https://[::1]:4443")
        XCTAssertEqual(field.text, draft)
    }

    func testKeyboardStoresOnlyAMaskAndEditingRemainsCorrect() throws {
        var draft = ""
        let control = UITextField()
        control.isSecureTextEntry = true
        let editor = RuntimeTokenField.Coordinator(token: Binding(get: { draft }, set: { draft = $0 }))
        func replace(_ range: NSRange, _ value: String) -> Bool {
            editor.textField(control, shouldChangeCharactersIn: range, replacementString: value)
        }
        XCTAssertFalse(replace(NSRange(location: 0, length: 0), "sample-token"))
        XCTAssertTrue(draft == "sample-token")
        XCTAssertEqual(control.text, String(repeating: "•", count: 12))
        XCTAssertFalse(replace(NSRange(location: 7, length: 5), "id"))
        XCTAssertTrue(draft == "sample-id")
        XCTAssertEqual(control.text, String(repeating: "•", count: 9))
        XCTAssertFalse(replace(NSRange(location: 6, length: 3), ""))
        XCTAssertTrue(draft == "sample")
        XCTAssertTrue(editor.textFieldShouldEndEditing(control))
        XCTAssertTrue((control.text ?? "").isEmpty)
        XCTAssertTrue(draft == "sample")
        XCTAssertFalse(replace(NSRange(location: 0, length: 0), "replacement"))
        XCTAssertTrue(draft == "replacement")
        editor.retire(control)
        XCTAssertTrue((control.text ?? "").isEmpty)
        XCTAssertTrue(control.isSecureTextEntry)
    }
}
