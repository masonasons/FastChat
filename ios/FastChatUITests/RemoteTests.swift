import XCTest

/// Remote sessions against a local Brynify server (tests/brynify_local.py) and
/// a desktop FastChat sharing a conversation called "Desk test chat" from a
/// computer called "Test Mac", whose model is tests/mock_server.py. Run with
/// TEST_RUNNER_FC_BRYNIFY_URL and TEST_RUNNER_FC_BRYNIFY_KEY set (xcodebuild
/// passes them on without the prefix); skipped without them.
final class RemoteTests: XCTestCase {
    func testWatchAndSendToAnotherComputer() throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["FC_BRYNIFY_URL"], let key = env["FC_BRYNIFY_KEY"] else {
            throw XCTSkip("No local Brynify server given")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FASTCHAT_TEST_SERVER"] = "http://127.0.0.1:8765"
        app.launchEnvironment["FASTCHAT_BRYNIFY_URL"] = url
        app.launchEnvironment["FASTCHAT_BRYNIFY_KEY"] = key
        app.launch()

        app.navigationBars.buttons["Remote sessions"].tap()
        let user = app.textFields["Username or email"]
        XCTAssertTrue(user.waitForExistence(timeout: 5))
        user.tap()
        user.typeText("tess")
        let password = app.secureTextFields["Password"]
        password.tap()
        password.typeText("password-tess")
        app.cells.staticTexts["Sign in"].tap()

        let computer = app.cells.staticTexts["Test Mac"]
        XCTAssertTrue(computer.waitForExistence(timeout: 20), "the computer is not listed")
        computer.tap()
        let conversation = app.cells.staticTexts["Desk test chat"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 30), "its conversation is not listed")
        conversation.tap()

        // Connected: the status says so.
        let connected = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Connected to Test Mac")).firstMatch
        XCTAssertTrue(connected.waitForExistence(timeout: 30), "not connected")

        let box = app.textViews["Message"]
        box.tap()
        box.typeText("Hello from the phone")
        app.buttons["Send"].tap()

        // Sent there as if typed there; the model there answers, and the
        // answer comes back here.
        let mine = app.cells.containing(NSPredicate(format: "label BEGINSWITH %@", "You: Hello from the phone")).firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 40), "the message did not come back from the host")
        let answer = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "This is the second sentence.")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 40), "no answer from the host's model")
    }
}
