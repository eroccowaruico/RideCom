#if os(iOS) && targetEnvironment(simulator)
import XCTest

extension BackgroundCallLifecycleUITests {
    @MainActor
    @objc func testTransmitInIsolatedTrialGroup() throws {
        continueAfterFailure = false
        if ProcessInfo.processInfo.environment["RIDEINTERCOM_TRIAL_RUNNER_LOSS"] == "1" {
            try startTransmissionForRunnerLoss()
            return
        }
        let app = XCUIApplication()
        defer { app.terminate() }
        let groupName = "Transmit rehearsal " + UUID().uuidString.prefix(8)
        let groupID = try createSavedTrialGroup(in: app, groupName: groupName)
        app.buttons["standardGroup-" + groupID].firstMatch.tap()
        allowTrialMicrophoneIfRequested()
        let mute = app.buttons["standardMuteButton"].firstMatch
        XCTAssertTrue(mute.waitForExistence(timeout: 10))
        if !mute.isSelected { mute.tap() }
        XCTAssertEqual(transmitInTrialCall(app, groupName: groupName + " mismatch", duration: 0), .refused)
        XCTAssertTrue(mute.isSelected)
        XCTAssertEqual(transmitInTrialCall(app, groupName: groupName, duration: 0.5), .finished)
        XCTAssertTrue(mute.isSelected)
        XCTAssertEqual(transmitInTrialCall(app, groupName: groupName, duration: 0.5, shouldContinue: { false }),
                       .interrupted)
        XCTAssertTrue(mute.isSelected)
    }

    @MainActor
    private func startTransmissionForRunnerLoss() throws {
        let app = XCUIApplication()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let groupName: String
        if let groupID = ProcessInfo.processInfo.environment["RIDEINTERCOM_TRIAL_RUNNER_GROUP"].flatMap(UUID.init) {
            groupName = "RideCom Trial " + groupID.uuidString.prefix(8)
        } else {
            groupName = "Transmit deadline rehearsal"
            let groupID = try saveTrialGroup(in: app, groupName: groupName)
            app.buttons["standardGroup-" + groupID].firstMatch.tap()
        }
        let mute = app.buttons["standardMuteButton"].firstMatch
        XCTAssertTrue(mute.waitForExistence(timeout: 10))
        if !mute.isSelected { mute.tap() }
        _ = transmitInTrialCall(app, groupName: groupName, duration: 30)
        XCTFail("The driver did not terminate the test runner")
    }

    @MainActor
    func createSavedTrialGroup(in app: XCUIApplication, groupName: String) throws -> String {
        app.resetAuthorizationStatus(for: .microphone)
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = ["RIDEINTERCOM_LOCAL_TESTING": "1", "RIDEINTERCOM_ACCOUNT_FIXTURE": "signed-in",
                                 "RIDEINTERCOM_INTERFACE_FIXTURE": "standard"]
        app.launch()
        return try saveTrialGroup(in: app, groupName: groupName)
    }

    @MainActor
    private func saveTrialGroup(in app: XCUIApplication, groupName: String) throws -> String {
        let groups = app.tabBars.buttons["Groups"]
        XCTAssertTrue(groups.waitForExistence(timeout: 8))
        groups.tap()
        let create = app.buttons["standardCreateGroupButton"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        let field = app.textFields["savedUsersGroupNameField"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        let oldName = try XCTUnwrap(field.value as? String)
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldName.count) + groupName)
        app.buttons["saveUserSelectionButton"].tap()
        allowTrialMicrophoneIfRequested()
        let initialEnd = app.buttons["standardEndCallButton"].firstMatch
        if app.buttons["callAccessoryOpenButton"].firstMatch.exists { app.openCurrentCall() }
        if initialEnd.exists {
            initialEnd.tap()
            app.alerts.buttons["standardConfirmEndCallButton"].firstMatch.tap()
            XCTAssertTrue(initialEnd.waitForNonExistence(timeout: 5))
        }
        app.closeCallIfOpen()
        XCTAssertTrue(groups.waitForExistence(timeout: 5))
        groups.tap()
        let prefix = "standardGroup-"
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                   prefix, groupName)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        return try XCTUnwrap(UUID(uuidString: String(row.identifier.dropFirst(prefix.count)))).uuidString
    }

    @MainActor
    func allowTrialMicrophoneIfRequested() {
        let permission = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .alerts["kTCCServiceMicrophone-alert"].firstMatch
        if permission.waitForExistence(timeout: 3) {
            permission.buttons["kTCCServiceMicrophone-allow-button"].firstMatch.tap()
        }
    }

    private enum TransmissionResult { case refused, interrupted, finished }

    @MainActor
    private func transmitInTrialCall(
        _ app: XCUIApplication, groupName: String, duration: TimeInterval,
        shouldContinue: () -> Bool = { true }
    ) -> TransmissionResult {
        let end = app.buttons["standardEndCallButton"].firstMatch
        let hero = app.descendants(matching: .any).matching(identifier: "standardCallHero")
        let mute = app.buttons["standardMuteButton"].firstMatch
        func isTrialVisible() -> Bool {
            end.exists && hero.count == 1 && hero.firstMatch.label.hasSuffix(", " + groupName) && mute.isHittable
        }
        guard isTrialVisible(), mute.isSelected else { return .refused }

        var restored = false
        var completed = false
        defer {
            if isTrialVisible() {
                if !mute.isSelected { mute.tap() }
                restored = mute.isSelected
            }
            XCTAssertTrue(restored, "Could not confirm that the trial microphone was muted again")
            if restored && completed {
                FileHandle.standardOutput.write(Data("RIDE_INSTALLED_TRIAL_TRANSMISSION_FINISHED\n".utf8))
            }
        }
        mute.tap()
        guard isTrialVisible(), !mute.isSelected else { return .interrupted }
        FileHandle.standardOutput.write(Data("RIDE_INSTALLED_TRIAL_TRANSMISSION_STARTED\n".utf8))
        let deadline = ProcessInfo.processInfo.systemUptime + duration
        while ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            guard shouldContinue(), isTrialVisible(), !mute.isSelected else { return .interrupted }
        }
        completed = true
        return .finished
    }
}
#endif
