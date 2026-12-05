#if os(iOS)
import XCTest

extension BackgroundCallLifecycleUITests {
    @MainActor
    @objc func testStartSavedTrialGroupMuted() throws {
        let app = XCUIApplication()
        let trialID: UUID
        let groupName: String
        let groupID: String
        #if targetEnvironment(simulator)
        addTeardownBlock { @MainActor in app.terminate() }
        trialID = UUID()
        groupName = "RideCom Trial " + trialID.uuidString.prefix(8)
        groupID = try createSavedTrialGroup(in: app, groupName: groupName)
        #else
        let suppliedID = ProcessInfo.processInfo.environment["RIDEINTERCOM_INSTALLED_TRIAL_ID"]
        try XCTSkipIf(suppliedID == nil, "No saved group was scheduled for this device run")
        trialID = try XCTUnwrap(suppliedID.flatMap(UUID.init(uuidString:)), "Invalid trial identifier")
        groupName = "RideCom Trial " + trialID.uuidString.prefix(8)
        groupID = trialID.uuidString
        app.activate()
        #endif

        let end = trialEndButton(in: app)
        assertNoTrialCall(in: app, end: end)
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 8), "The installed app is not ready")
        let groups = tabBar.buttons["groupsTab"].firstMatch
        FileHandle.standardOutput.write(Data("RIDE_INSTALLED_SAVED_GROUP_READY\n".utf8))
        if !groups.exists {
            tabBar.buttons["usersTab"].firstMatch.tap()
            let messages = ["You were invited to \(groupName). Connect from the Groups tab.",
                            "\(groupName)に招待されました。グループタブから接続できます。"]
            let offer = app.alerts.containing(.staticText, identifier: messages[0])
            let localizedOffer = app.alerts.containing(.staticText, identifier: messages[1])
            let show = offer.buttons["Show"].firstMatch
            let localizedShow = localizedOffer.buttons["表示する"].firstMatch
            let deadline = ProcessInfo.processInfo.systemUptime + 30
            while !groups.exists && ProcessInfo.processInfo.systemUptime < deadline {
                if show.exists { show.tap(); break }
                if localizedShow.exists { localizedShow.tap(); break }
                RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            }
        }
        XCTAssertTrue(groups.waitForExistence(timeout: 5), "The trial group tab is unavailable")
        groups.tap()
        let row = app.buttons["standardGroup-" + groupID].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "The exact saved trial group did not arrive")
        XCTAssertTrue(row.label.contains(groupName), "The saved trial group has a different name")
        assertNoTrialCall(in: app, end: end)
        row.tap()
        #if targetEnvironment(simulator)
        allowTrialMicrophoneIfRequested()
        #endif
        XCTAssertTrue(end.waitForExistence(timeout: 10), "The saved trial group did not start a call")
        confirmMutedTrial(in: app, end: end, groupName: groupName)
    }
}
#endif
