#if os(iOS) && targetEnvironment(simulator)
import XCTest

extension BackgroundCallLifecycleUITests {
    @MainActor
    @objc func testTransmitInIsolatedTrialGroup() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        let groupName = try createTrialCall(in: app)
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
    private func createTrialCall(in app: XCUIApplication) throws -> String {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = ["RIDEINTERCOM_LOCAL_TESTING": "1", "RIDEINTERCOM_ACCOUNT_FIXTURE": "signed-in",
                                 "RIDEINTERCOM_INTERFACE_FIXTURE": "standard"]
        app.launch()
        let groups = app.tabBars.buttons["Groups"]
        XCTAssertTrue(groups.waitForExistence(timeout: 8))
        groups.tap()
        let create = app.buttons["standardCreateGroupButton"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        let field = app.textFields["savedUsersGroupNameField"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        let oldName = try XCTUnwrap(field.value as? String)
        let groupName = "Transmit rehearsal " + UUID().uuidString.prefix(8)
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldName.count) + groupName)
        app.buttons["saveUserSelectionButton"].tap()
        let permission = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .alerts["kTCCServiceMicrophone-alert"].firstMatch
        if permission.waitForExistence(timeout: 3) {
            permission.buttons["kTCCServiceMicrophone-allow-button"].firstMatch.tap()
        }
        XCTAssertTrue(app.buttons["standardEndCallButton"].waitForExistence(timeout: 8))
        return groupName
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
