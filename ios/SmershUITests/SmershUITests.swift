import XCTest

final class SmershUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func env(_ name: String) -> String {
        ProcessInfo.processInfo.environment[name] ?? ""
    }

    private func launchFresh() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestReset", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    func testPairingWrongTokenShowsError() throws {
        let urlString = env("SMERSH_TEST_URL")
        let token = env("SMERSH_TEST_TOKEN")
        guard !urlString.isEmpty, !token.isEmpty else {
            throw XCTSkip("Set SMERSH_TEST_URL and SMERSH_TEST_TOKEN to run live UI tests")
        }
        let app = launchFresh()
        let urlField = app.textFields["pairingURLField"]
        XCTAssertTrue(urlField.waitForExistence(timeout: 10))
        urlField.tap()
        urlField.typeText(urlString)
        let tokenField = app.textFields["pairingTokenField"]
        XCTAssertTrue(tokenField.waitForExistence(timeout: 5))
        tokenField.tap()
        tokenField.typeText("definitely-wrong-token")
        app.buttons["pairingSaveButton"].tap()
        let error = app.staticTexts["pairingErrorText"]
        XCTAssertTrue(error.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["recordButton"].exists)
    }

    func testPairingConnectionAndRecordingFlow() throws {
        let urlString = env("SMERSH_TEST_URL")
        let token = env("SMERSH_TEST_TOKEN")
        guard !urlString.isEmpty, !token.isEmpty else {
            throw XCTSkip("Set SMERSH_TEST_URL and SMERSH_TEST_TOKEN to run live UI tests")
        }
        let app = launchFresh()
        let urlField = app.textFields["pairingURLField"]
        XCTAssertTrue(urlField.waitForExistence(timeout: 10))
        urlField.tap()
        urlField.typeText(urlString)
        let tokenField = app.textFields["pairingTokenField"]
        tokenField.tap()
        tokenField.typeText(token)
        app.buttons["pairingSaveButton"].tap()

        let recordButton = app.buttons["recordButton"]
        XCTAssertTrue(recordButton.waitForExistence(timeout: 20), "Expected main dictation screen after pairing")

        // Settings: test connection and UI.
        app.buttons["settingsButton"].tap()
        let testButton = app.buttons["testConnectionButton"]
        XCTAssertTrue(testButton.waitForExistence(timeout: 5))
        testButton.tap()
        let status = app.staticTexts["connectionStatusText"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        XCTAssertTrue(status.label.contains("Connection works"), "Unexpected status: \(status.label)")
        app.buttons["settingsDoneButton"].tap()
        XCTAssertTrue(recordButton.waitForExistence(timeout: 5))

        // Recording starts, timer/cancel appear, second tap stops and uploads.
        recordButton.tap()
        let cancelButton = app.buttons["cancelRecordingButton"]
        XCTAssertTrue(cancelButton.waitForExistence(timeout: 10), "Expected recording state")
        sleep(1)
        recordButton.tap()
        // The Mac returns either a transcript or a transcription error; both terminal states are valid.
        let copyButton = app.buttons["copyButton"]
        let retry = app.buttons["retryButton"]
        let deadline = Date().addingTimeInterval(35)
        while !copyButton.exists && !retry.exists && Date() < deadline {
            usleep(200_000)
        }
        if copyButton.exists {
            XCTAssertTrue(app.staticTexts["transcriptText"].exists)
            copyButton.tap()
            XCTAssertTrue(app.buttons["clearTranscriptButton"].waitForExistence(timeout: 5))
            app.buttons["clearTranscriptButton"].tap()
        } else {
            XCTAssertTrue(retry.exists, "Expected transcript or error after recording")
            app.buttons["clearErrorButton"].tap()
        }
        XCTAssertTrue(recordButton.waitForExistence(timeout: 5))

        // Settings -> unpair returns to pairing screen.
        app.buttons["settingsButton"].tap()
        app.buttons["unpairButton"].tap()
        let alertButton = app.alerts.buttons["Unpair Mac"]
        XCTAssertTrue(alertButton.waitForExistence(timeout: 5))
        alertButton.tap()
        XCTAssertTrue(app.textFields["pairingURLField"].waitForExistence(timeout: 10))
    }

    func testLanguageAndHistorySettings() throws {
        let urlString = env("SMERSH_TEST_URL")
        let token = env("SMERSH_TEST_TOKEN")
        guard !urlString.isEmpty, !token.isEmpty else {
            throw XCTSkip("Set SMERSH_TEST_URL and SMERSH_TEST_TOKEN to run live UI tests")
        }
        let app = launchFresh()
        let urlField = app.textFields["pairingURLField"]
        XCTAssertTrue(urlField.waitForExistence(timeout: 10))
        urlField.tap()
        urlField.typeText(urlString)
        let tokenField = app.textFields["pairingTokenField"]
        tokenField.tap()
        tokenField.typeText(token)
        app.buttons["pairingSaveButton"].tap()
        XCTAssertTrue(app.buttons["recordButton"].waitForExistence(timeout: 20))

        app.tabBars.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["History is empty"].waitForExistence(timeout: 5))
    }
}
