import XCTest

final class SmershUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func env(_ name: String) -> String {
        ProcessInfo.processInfo.environment[name] ?? ""
    }

    private func launchFresh(useFakeLocalEngine: Bool = true,
                             slowFakeLocalEngine: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = ["-uiTestReset", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if useFakeLocalEngine {
            arguments.append("-uiTestUseFakeLocalEngine")
        }
        if slowFakeLocalEngine {
            arguments.append("-uiTestSlowFakeEngine")
        }
        app.launchArguments = arguments
        app.launch()
        return app
    }

    private func liveMacCredentials() throws -> (url: String, token: String) {
        let urlString = env("SMERSH_TEST_URL")
        let token = env("SMERSH_TEST_TOKEN")
        guard !urlString.isEmpty, !token.isEmpty else {
            throw XCTSkip("Set SMERSH_TEST_URL and SMERSH_TEST_TOKEN to run live UI tests")
        }
        return (urlString, token)
    }

    private func openPairingFromSettings(_ app: XCUIApplication) {
        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Expected Settings button on dictation screen")
        settings.tap()
        let connect = app.buttons["connectMacButton"]
        XCTAssertTrue(connect.waitForExistence(timeout: 5), "Expected optional Connect Mac row in Settings")
        connect.tap()
    }

    private func fillPairing(url: String, token: String, in app: XCUIApplication) {
        let urlField = app.textFields["pairingURLField"]
        XCTAssertTrue(urlField.waitForExistence(timeout: 10))
        urlField.tap()
        urlField.typeText(url)
        let tokenField = app.textFields["pairingTokenField"]
        XCTAssertTrue(tokenField.waitForExistence(timeout: 5))
        tokenField.tap()
        tokenField.typeText(token)
        app.buttons["pairingSaveButton"].tap()
    }

    /// Microphone permission is a system alert on a fresh simulator; allow it
    /// so the fake-engine recording flow can exercise the real recorder.
    private func allowMicrophoneIfPrompted(in app: XCUIApplication) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let springAlert = springboard.alerts.firstMatch
        if springAlert.waitForExistence(timeout: 2) {
            if tapAllow(in: springAlert) { return }
        }
        let appAlert = app.alerts.firstMatch
        if appAlert.waitForExistence(timeout: 1) {
            _ = tapAllow(in: appAlert)
        }
    }

    private func tapAllow(in alert: XCUIElement) -> Bool {
        for label in ["Allow", "Allow While Using App", "OK", "Разрешить"] {
            let button = alert.buttons[label].firstMatch
            if button.exists {
                button.tap()
                return true
            }
        }
        return false
    }

    func testPairingWrongTokenShowsError() throws {
        let credentials = try liveMacCredentials()
        let app = launchFresh()
        let recordButton = app.buttons["recordButton"]
        XCTAssertTrue(recordButton.waitForExistence(timeout: 10),
                      "Expected dictation screen at launch without pairing")

        openPairingFromSettings(app)
        fillPairing(url: credentials.url, token: "definitely-wrong-token", in: app)
        let error = app.staticTexts["pairingErrorText"]
        XCTAssertTrue(error.waitForExistence(timeout: 20))
        XCTAssertTrue(app.textFields["pairingURLField"].exists, "Pairing sheet must stay open on error")
        XCTAssertFalse(app.buttons["recordButton"].isHittable,
                       "Dictation must not be reachable while the pairing sheet is open")
    }

    func testLocalRecordingFlowWithoutMac() throws {
        let app = launchFresh()
        let recordButton = app.buttons["recordButton"]
        XCTAssertTrue(recordButton.waitForExistence(timeout: 10),
                      "Expected dictation screen at launch (local is the default, no pairing gate)")
        XCTAssertFalse(app.textFields["pairingURLField"].exists, "Pairing must not be mandatory")

        recordButton.tap()
        allowMicrophoneIfPrompted(in: app)
        let cancelButton = app.buttons["cancelRecordingButton"]
        XCTAssertTrue(cancelButton.waitForExistence(timeout: 10), "Expected recording state")
        sleep(1)
        recordButton.tap()

        let transcript = app.staticTexts["transcriptText"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 15),
                      "Expected transcript from the fake local engine")
        XCTAssertEqual(transcript.label, "Smersh test transcript")

        // Automatic clipboard copy shows the copied badge and updates the copy button.
        let copiedBadge = app.descendants(matching: .any).matching(identifier: "copiedBadge").firstMatch
        XCTAssertTrue(copiedBadge.waitForExistence(timeout: 2),
                      "Expected automatic clipboard copy feedback")
        XCTAssertTrue(app.buttons["copyButton"].exists)

        app.buttons["clearTranscriptButton"].tap()
        XCTAssertTrue(recordButton.waitForExistence(timeout: 5))
    }

    func testCancelTranscriptionDuringProcessing() throws {
        let app = launchFresh(slowFakeLocalEngine: true)
        let recordButton = app.buttons["recordButton"]
        XCTAssertTrue(recordButton.waitForExistence(timeout: 10),
                      "Expected dictation screen at launch")

        recordButton.tap()
        allowMicrophoneIfPrompted(in: app)
        let cancelRecording = app.buttons["cancelRecordingButton"]
        XCTAssertTrue(cancelRecording.waitForExistence(timeout: 10), "Expected recording state")
        sleep(1)
        recordButton.tap()

        let cancelTranscription = app.buttons["cancelTranscriptionButton"]
        XCTAssertTrue(cancelTranscription.waitForExistence(timeout: 5),
                      "Expected Cancel button while transcribing")
        let progressText = app.staticTexts["transcriptionProgressText"]
        XCTAssertTrue(progressText.waitForExistence(timeout: 5),
                      "Expected transcription progress text while processing")

        cancelTranscription.tap()
        let transcript = app.staticTexts["transcriptText"]
        XCTAssertFalse(transcript.waitForExistence(timeout: 3),
                       "Cancelled transcription must not produce a transcript")
        XCTAssertFalse(cancelTranscription.exists)
        XCTAssertTrue(recordButton.waitForExistence(timeout: 5))
        XCTAssertTrue(recordButton.isHittable, "Record button must be usable after cancelling")
    }

    func testMacPairingConnectionAndRecordingFlow() throws {
        let credentials = try liveMacCredentials()
        let app = launchFresh(useFakeLocalEngine: false)
        let recordButton = app.buttons["recordButton"]
        XCTAssertTrue(recordButton.waitForExistence(timeout: 10))

        openPairingFromSettings(app)
        fillPairing(url: credentials.url, token: credentials.token, in: app)

        // Pairing sheet dismisses on success and returns to Settings.
        let testButton = app.buttons["testConnectionButton"]
        XCTAssertTrue(testButton.waitForExistence(timeout: 20), "Expected paired Mac section in Settings")
        testButton.tap()
        let status = app.staticTexts["connectionStatusText"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        XCTAssertTrue(status.label.contains("Connection works"), "Unexpected status: \(status.label)")
        app.buttons["settingsDoneButton"].tap()
        XCTAssertTrue(recordButton.waitForExistence(timeout: 5))

        // Recording starts, timer/cancel appear, second tap stops and uploads to Mac.
        recordButton.tap()
        allowMicrophoneIfPrompted(in: app)
        let cancelButton = app.buttons["cancelRecordingButton"]
        XCTAssertTrue(cancelButton.waitForExistence(timeout: 10), "Expected recording state")
        sleep(1)
        recordButton.tap()
        // The Mac returns either a transcript or a transcription error; both terminal states are valid.
        let copyButton = app.buttons["copyButton"]
        let retry = app.buttons["retryButton"]
        let needsModel = app.buttons["downloadModelButton"]
        let deadline = Date().addingTimeInterval(35)
        while !copyButton.exists && !retry.exists && !needsModel.exists && Date() < deadline {
            usleep(200_000)
        }
        if copyButton.exists {
            XCTAssertTrue(app.staticTexts["transcriptText"].exists)
            copyButton.tap()
            XCTAssertTrue(app.buttons["clearTranscriptButton"].waitForExistence(timeout: 5))
            app.buttons["clearTranscriptButton"].tap()
        } else {
            XCTAssertTrue(retry.exists,
                          "Expected transcript or error after recording; got local model prompt instead of the Mac path")
            app.buttons["clearErrorButton"].tap()
        }
        XCTAssertTrue(recordButton.waitForExistence(timeout: 5))

        // Settings -> unpair closes Settings and returns to local mode with optional Mac.
        app.buttons["settingsButton"].tap()
        let unpair = app.buttons["unpairButton"]
        XCTAssertTrue(unpair.waitForExistence(timeout: 5))
        unpair.tap()
        let alertButton = app.alerts.buttons["Unpair Mac"]
        XCTAssertTrue(alertButton.waitForExistence(timeout: 5))
        alertButton.tap()
        XCTAssertTrue(recordButton.waitForExistence(timeout: 10), "Expected dictation screen after unpairing")
        app.buttons["settingsButton"].tap()
        XCTAssertTrue(app.buttons["connectMacButton"].waitForExistence(timeout: 5),
                      "Expected optional Connect Mac row after unpairing")
        app.buttons["settingsDoneButton"].tap()
    }

    func testSettingsModelSectionDefaultsToBalanced() throws {
        let app = launchFresh()
        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10),
                      "Expected Settings button on dictation screen")
        settings.tap()

        let section = app.staticTexts["modelSection"]
        XCTAssertTrue(section.waitForExistence(timeout: 5),
                      "Expected Speech model section in Settings")
        XCTAssertTrue(section.label.localizedCaseInsensitiveContains("speech model"),
                      "Unexpected model section title: \(section.label)")

        let picker = app.descendants(matching: .any).matching(identifier: "modelPresetPicker").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5),
                      "Expected model preset picker in Settings")
        let pickerDescription = "\(picker.label) \(picker.value ?? "")"
        XCTAssertTrue(pickerDescription.contains("Balanced"),
                      "Expected balanced preset by default; got: \(pickerDescription)")

        let status = app.staticTexts["modelStatusText"]
        XCTAssertTrue(status.waitForExistence(timeout: 5),
                      "Expected model status text in Settings")
        XCTAssertTrue(status.label.contains("Model not downloaded"),
                      "Unexpected model status: \(status.label)")

        let download = app.buttons["modelDownloadButton"]
        XCTAssertTrue(download.waitForExistence(timeout: 5),
                      "Expected Download model button for the not-downloaded state")
        XCTAssertFalse(app.buttons["modelDeleteButton"].exists,
                       "Delete model must stay hidden until the model is downloaded")
        XCTAssertTrue(app.staticTexts["modelFreeSpaceText"].exists,
                      "Expected free-space row in the model section")
    }

    func testLanguageAndHistorySettings() throws {
        let app = launchFresh()
        XCTAssertTrue(app.buttons["recordButton"].waitForExistence(timeout: 10),
                      "Expected dictation screen at launch without pairing")

        app.tabBars.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["History is empty"].waitForExistence(timeout: 5))
    }
}
