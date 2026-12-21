import XCTest

/// Attachments, a conversation's own settings, and the sound and speech
/// settings, against tests/mock_server.py (port 8765).
final class FeatureTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["FASTCHAT_TEST_SERVER"] = "http://127.0.0.1:8765"
    }

    func testSendWithAnAttachment() {
        app.launchEnvironment["FASTCHAT_TEST_ATTACHMENT"] = "1"
        app.launch()
        app.navigationBars.buttons["New conversation"].tap()
        // The attachment shows above the message box, removable.
        let attached = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Attachment: square.jpg")).firstMatch
        XCTAssertTrue(attached.waitForExistence(timeout: 5), "the attachment is not shown")
        let box = app.textViews["Message"]
        box.tap()
        box.typeText("What colour is this?")
        app.buttons["Send"].tap()
        // Sent with it: the row says so, and the model answered.
        let mine = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "1 attachment")).firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 10), "the message does not carry the attachment")
        let answer = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "This is the second sentence.")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20), "no answer")
        XCTAssertFalse(attached.exists, "the attachment stayed after sending")
    }

    func testConversationSettings() {
        app.launch()
        app.navigationBars.buttons["New conversation"].tap()
        app.navigationBars.buttons["Conversation menu"].tap()
        app.buttons["Conversation settings"].tap()
        let temperature = app.cells.staticTexts["Temperature"]
        XCTAssertTrue(temperature.waitForExistence(timeout: 5))
        temperature.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("0.5")
        app.alerts.buttons["Set"].tap()
        XCTAssertTrue(app.cells.staticTexts["0.5"].waitForExistence(timeout: 5), "the temperature was not kept")

        app.cells.staticTexts["Read responses"].tap()
        app.cells.staticTexts["While streaming"].tap()
        XCTAssertTrue(app.cells.staticTexts["While streaming"].waitForExistence(timeout: 5))
    }

    func testSoundAndSpeechSettings() {
        app.launch()
        app.navigationBars.buttons["Settings"].tap()
        app.cells.staticTexts["Sounds"].tap()
        XCTAssertTrue(app.switches["Sounds"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.cells.staticTexts["Import a sound pack"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.cells.staticTexts["Speech"].tap()
        XCTAssertTrue(app.cells.staticTexts["Speak with"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.cells.staticTexts["Events"].tap()
        XCTAssertTrue(app.cells.staticTexts["Response complete"].waitForExistence(timeout: 5))
    }
}
