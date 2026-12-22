import XCTest

/// Remote sessions against a local Brynify server (tests/brynify_local.py) and
/// a desktop FastChat sharing a conversation called "Desk test chat" from a
/// computer called "Test Mac", whose model is tests/mock_server.py. Run with
/// TEST_RUNNER_FC_BRYNIFY_URL and TEST_RUNNER_FC_BRYNIFY_KEY set (xcodebuild
/// passes them on without the prefix); skipped without them. The watch-only
/// test also needs Test Mac shared with the account "other" to watch only.
final class RemoteTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch() throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["FC_BRYNIFY_URL"], let key = env["FC_BRYNIFY_KEY"] else {
            throw XCTSkip("No local Brynify server given")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["FASTCHAT_TEST_SERVER"] = "http://127.0.0.1:8765"
        app.launchEnvironment["FASTCHAT_BRYNIFY_URL"] = url
        app.launchEnvironment["FASTCHAT_BRYNIFY_KEY"] = key
        app.launch()
    }

    private func signIn(_ user: String, _ password: String) {
        app.navigationBars.buttons["Remote sessions"].tap()
        let field = app.textFields["Username or email"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(user)
        let secret = app.secureTextFields["Password"]
        secret.tap()
        secret.typeText(password)
        app.cells.staticTexts["Sign in"].tap()
    }

    private func cell(containing text: String) -> XCUIElement {
        app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func testWatchAndSendToAnotherComputer() throws {
        try launch()
        signIn("tess", "password-tess")
        let computer = app.cells.staticTexts["Test Mac"]
        XCTAssertTrue(computer.waitForExistence(timeout: 20), "the computer is not listed")
        computer.tap()
        let conversation = app.cells.staticTexts["Desk test chat"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 30), "its conversation is not listed")
        conversation.tap()

        let connected = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Connected to Test Mac")).firstMatch
        XCTAssertTrue(connected.waitForExistence(timeout: 30), "not connected")

        let box = app.textViews["Message"]
        box.tap()
        box.typeText("Hello from the phone")
        app.buttons["Send"].tap()

        let mine = app.cells.containing(NSPredicate(format: "label BEGINSWITH %@", "You: Hello from the phone")).firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 40), "the message did not come back from the host")
        XCTAssertTrue(cell(containing: "This is the second sentence.").waitForExistence(timeout: 40), "no answer from the host's model")
    }

    /// A new conversation there, a message in it, renamed and changed there, then deleted.
    func testNewConversationThereAndChangeIt() throws {
        try launch()
        signIn("tess", "password-tess")
        let computer = app.cells.staticTexts["Test Mac"]
        XCTAssertTrue(computer.waitForExistence(timeout: 20))
        computer.tap()
        XCTAssertTrue(app.cells.staticTexts["Desk test chat"].waitForExistence(timeout: 30))

        app.navigationBars.buttons["New conversation"].tap()
        let title = app.textFields["Title, optional"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Phone made this")
        app.navigationBars.buttons["Start"].tap()

        let box = app.textViews["Message"]
        XCTAssertTrue(box.waitForExistence(timeout: 30), "the new conversation did not open")
        let connected = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Connected to Test Mac")).firstMatch
        XCTAssertTrue(connected.waitForExistence(timeout: 30), "not connected to the new conversation")
        box.tap()
        box.typeText("First words")
        app.buttons["Send"].tap()
        XCTAssertTrue(cell(containing: "This is the second sentence.").waitForExistence(timeout: 40), "no answer in the new conversation")

        // Renamed there.
        app.navigationBars.buttons["Conversation menu"].tap()
        app.buttons["Rename"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.clearAndType("Renamed from the phone")
        app.alerts.buttons["Rename"].tap()
        XCTAssertTrue(app.navigationBars["Renamed from the phone on Test Mac"].waitForExistence(timeout: 30), "not renamed there")

        // A setting changed there.
        app.navigationBars.buttons["Conversation menu"].tap()
        app.buttons["Conversation settings"].tap()
        let temperature = app.cells.staticTexts["Temperature"]
        XCTAssertTrue(temperature.waitForExistence(timeout: 5))
        temperature.tap()
        let number = app.alerts.textFields.firstMatch
        XCTAssertTrue(number.waitForExistence(timeout: 5))
        number.typeText("0.5")
        app.alerts.buttons["Set"].tap()
        XCTAssertTrue(app.cells.staticTexts["0.5"].waitForExistence(timeout: 30), "the temperature was not changed there")

        // Back to the list, where it is deleted there.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let row = cell(containing: "Renamed from the phone")
        XCTAssertTrue(row.waitForExistence(timeout: 30), "the renamed conversation is not listed")
        row.swipeLeft()
        app.buttons["Delete"].tap()
        app.alerts.buttons["Delete"].tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: row)
        waitForExpectations(timeout: 30)
    }

    /// A computer shared to watch only: its conversations read, nothing to write.
    func testWatchOnlySharedComputer() throws {
        try launch()
        signIn("other", "password-other")
        let shared = cell(containing: "shared by tess, watch only")
        XCTAssertTrue(shared.waitForExistence(timeout: 20), "the shared computer is not listed as watch only")
        shared.tap()
        XCTAssertFalse(app.navigationBars.buttons["New conversation"].exists, "watch only offers a new conversation")
        let conversation = app.cells.staticTexts["Desk test chat"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 30))
        conversation.tap()
        XCTAssertTrue(cell(containing: "Hello from the phone").waitForExistence(timeout: 30), "its messages are not shown")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Watch only")).firstMatch.exists)
        XCTAssertFalse(app.textViews["Message"].isHittable, "watch only shows the message box")
    }
}

extension XCUIElement {
    func clearAndType(_ text: String) {
        tap()
        if let current = value as? String, !current.isEmpty {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        typeText(text)
    }
}
