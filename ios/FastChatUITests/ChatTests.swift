import XCTest

/// Drives FastChat with VoiceOver's view of it (accessibility labels), against
/// tests/mock_server.py on the Mac (port 8765), which the simulator reaches as
/// localhost.
final class ChatTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["FASTCHAT_TEST_SERVER"] = "http://127.0.0.1:8765"
        app.launch()
    }

    func testSendAndReceive() {
        app.navigationBars.buttons["New conversation"].tap()
        let box = app.textViews["Message"]
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        box.tap()
        box.typeText("Hi there")
        app.buttons["Send"].tap()

        // The answer streams in and is kept as a row of its own.
        let answer = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "This is the second sentence.")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20), "no answer row")
        XCTAssertTrue(app.cells.containing(NSPredicate(format: "label BEGINSWITH %@", "You: Hi there")).firstMatch.exists)

        // The conversation is listed, named from its first exchange.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let row = app.cells.element(boundBy: 0)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("message") || (row.value as? String ?? "").contains("2 messages"),
                      "row: \(row.label) \(String(describing: row.value))")
    }

    func testProviderListedInSettings() {
        app.navigationBars.buttons["Settings"].tap()
        XCTAssertTrue(app.cells.staticTexts["Providers"].waitForExistence(timeout: 5))
        app.cells.staticTexts["Providers"].tap()
        XCTAssertTrue(app.cells.containing(NSPredicate(format: "label CONTAINS %@", "Mock")).firstMatch.waitForExistence(timeout: 5))
    }
}
