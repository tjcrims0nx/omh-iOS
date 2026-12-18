import XCTest

final class WorkspaceTests: XCTestCase {
    func testFreshLaunchShowsOneWorkspaceAndNativeBridgeSettings() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["OpenMind"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Connection"].exists)
        XCTAssertFalse(app.buttons["OpenCode"].exists)
        app.buttons["Bridge"].tap()
        XCTAssertTrue(app.navigationBars["MCP Bridge"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Connect and list tools"].exists)
        XCTAssertFalse(app.buttons["Review tool call"].exists, "A disconnected bridge must not offer calls")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["OpenMind"].waitForExistence(timeout: 5))
    }

    func testRejectsInsecureRuntimeURL() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Connection"].tap()
        let address = app.textFields["https://runtime.example"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("http://localhost")
        let token = app.secureTextFields["Runtime access token"]
        XCTAssertTrue(token.exists)
        token.tap()
        token.typeText(String(repeating: "a", count: 32))
        app.buttons["Connect"].tap()
        XCTAssertTrue(app.staticTexts["Enter a root HTTPS address and its runtime token."].waitForExistence(timeout: 5))
    }
}
