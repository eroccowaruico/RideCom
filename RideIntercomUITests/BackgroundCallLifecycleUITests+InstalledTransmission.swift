#if os(iOS)
import XCTest

extension BackgroundCallLifecycleUITests {
    @MainActor
    @objc func testTransmitInInstalledTrialGroup() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["RIDEINTERCOM_INSTALLED_TRIAL_TRANSMIT"] == "1",
                          "No installed trial transmission was scheduled")
        continueAfterFailure = false
        let group = try XCTUnwrap(environment["RIDEINTERCOM_INSTALLED_TRIAL_ID"].flatMap(UUID.init))
        let app = XCUIApplication()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "The isolated trial app is not running")
        let armed = app.buttons["installedTrialMuteButton-" + group.uuidString].firstMatch
        XCTAssertTrue(armed.waitForExistence(timeout: 8), "The trial audio gate is not active for the requested group")
        XCTAssertTrue(armed.isHittable && armed.isSelected, "The trial must already be muted")
        let end = app.buttons["standardEndCallButton"].firstMatch
        XCTAssertTrue(end.exists, "The trial call is not visible")

        defer {
            if armed.isHittable && !armed.isSelected { armed.tap() }
        }
        armed.tap()
        XCTAssertTrue(armed.exists && !armed.isSelected, "The trial did not start transmitting")
        FileHandle.standardOutput.write(Data("RIDE_INSTALLED_TRIAL_TRANSMISSION_STARTED\n".utf8))
        let remuted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == TRUE AND selected == TRUE"),
                                               object: armed)
        XCTAssertEqual(XCTWaiter.wait(for: [remuted], timeout: 6.5), .completed, "The trial did not mute itself")
        XCTAssertTrue(end.exists, "The trial call ended while transmitting")
        FileHandle.standardOutput.write(Data("RIDE_INSTALLED_TRIAL_TRANSMISSION_FINISHED\n".utf8))
    }
}
#endif
