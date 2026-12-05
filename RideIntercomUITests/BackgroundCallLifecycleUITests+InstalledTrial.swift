#if os(iOS)
import XCTest

extension BackgroundCallLifecycleUITests {
    @MainActor
    @objc func testCheckInstalledInternetService() throws {
        #if targetEnvironment(simulator)
        try rehearseInstalledInternetService(layout: "advanced")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RIDEINTERCOM_CHECK_INSTALLED_INTERNET_STATUS"] == "1",
                          "No Internet service check was scheduled for this device run")
        let app = XCUIApplication()
        app.activate()
        try checkInstalledInternetService(in: app)
        #endif
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testCheckInstalledInternetServiceRestoresStandard() throws {
        try rehearseInstalledInternetService(layout: "standard")
    }

    @MainActor
    private func rehearseInstalledInternetService(layout: String) throws {
        let app = XCUIApplication()
        addTeardownBlock { @MainActor in app.terminate() }
        app.launchEnvironment = [
            "RIDEINTERCOM_LOCAL_TESTING": "1",
            "RIDEINTERCOM_ACCOUNT_FIXTURE": "signed-in",
            "RIDEINTERCOM_INTERFACE_FIXTURE": layout,
            "RIDEINTERCOM_INTERNET_ACCOUNT_FIXTURE": "credential-recovery"
        ]
        app.launch()
        try checkInstalledInternetService(in: app)
    }
    #endif

    @MainActor
    private func checkInstalledInternetService(in app: XCUIApplication) throws {
        let diagnostics = app.tabBars.buttons["Diagnostics"].firstMatch
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "The installed app is not ready")
        let hasActiveCall = app.buttons["standardEndCallButton"].firstMatch.exists
            || app.buttons["disconnectButton"].firstMatch.exists
            || app.buttons["callAccessoryOpenButton"].firstMatch.exists
        guard !hasActiveCall else {
            XCTFail("A call is already active")
            return
        }
        let restoreStandard = !diagnostics.exists
        if restoreStandard {
            addTeardownBlock { @MainActor in
                if diagnostics.exists { self.setInstalledTrialLayout("Standard", in: app) }
                XCTAssertFalse(diagnostics.exists, "The original app layout was not restored")
            }
            setInstalledTrialLayout("Advanced", in: app)
            XCTAssertTrue(diagnostics.waitForExistence(timeout: 5), "Advanced Diagnostics is unavailable")
        }
        app.openDiagnosticsTab()
        let picker = app.descendants(matching: .any)["diagnosticsPagePicker"].firstMatch
        let applied = picker.buttons["Applied"].firstMatch
        if !applied.exists { picker.tap() }
        let page = applied.exists ? applied : app.buttons["Applied"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 3))
        page.tap()

        guard performInstalledInternetServiceCheck(in: app) else { return }
        if restoreStandard {
            setInstalledTrialLayout("Standard", in: app)
            guard diagnostics.waitForNonExistence(timeout: 5) else {
                XCTFail("The original app layout was not restored")
                return
            }
        }
        #if !targetEnvironment(simulator)
        FileHandle.standardOutput.write(Data("RIDE_INSTALLED_INTERNET_AUTHORIZED\n".utf8))
        #endif
    }

    @MainActor
    private func performInstalledInternetServiceCheck(in app: XCUIApplication) -> Bool {
        let check = app.buttons["checkInternetService"].firstMatch
        let statusID = "internetServiceCheckStatus"
        let resultPrefix = statusID + "."
        let status = app.staticTexts.matching(NSPredicate(format: "identifier == %@ OR identifier BEGINSWITH %@",
                                                        statusID, resultPrefix)).firstMatch
        for _ in 0..<8 where !check.isHittable { app.swipeUp() }
        guard check.isHittable && status.exists else {
            XCTFail("The service check is unavailable")
            return false
        }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: check)
        guard XCTWaiter.wait(for: [ready], timeout: 15) == .completed else {
            XCTFail("No usable device credential")
            return false
        }
        let previousID = status.identifier
        let previousLabel = status.label
        let rejectedLabels = ["Internet calling could not verify this device.", "インターネット通話でこの端末を確認できませんでした。"]
        check.tap()
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(format:
            "(identifier BEGINSWITH %@ AND identifier != %@) OR "
                + "(identifier == %@ AND label != %@ AND (label BEGINSWITH %@ OR label BEGINSWITH %@ OR label IN %@))",
            argumentArray: [resultPrefix, previousID, statusID, previousLabel, "Authorized.", "Service check failed:",
                            rejectedLabels]),
            object: status)
        guard XCTWaiter.wait(for: [finished], timeout: 20) == .completed else {
            XCTFail("No fresh Internet service result before the deadline")
            return false
        }
        let identifier = status.identifier
        let hasResultID = identifier.hasPrefix(resultPrefix)
        #if targetEnvironment(simulator)
        let failed = hasResultID && identifier.hasSuffix(".failed")
        XCTAssertTrue(failed, "The isolated loopback must be unavailable")
        return failed
        #else
        let label = status.label
        if hasResultID ? identifier.hasSuffix(".authorized") : label.hasPrefix("Authorized.") { return true }
        let rejected = hasResultID ? identifier.hasSuffix(".rejected") : rejectedLabels.contains(label)
        if rejected { XCTFail("Internet service rejected the saved device credential") } else {
            XCTFail("Internet service check failed")
        }
        return false
        #endif
    }

    @MainActor
    private func setInstalledTrialLayout(_ layout: String, in app: XCUIApplication) {
        let settings = app.tabBars.buttons["settingsTab"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        if layout == "Advanced" {
            let more = app.buttons["moreSettingsLink"].firstMatch
            for _ in 0..<8 where !more.isHittable { app.swipeUp() }
            XCTAssertTrue(more.isHittable)
            more.tap()
        }
        let picker = app.descendants(matching: .any)["interfaceModePicker"].firstMatch
        let labels = layout == "Standard" ? [layout, "標準"] : [layout, "詳細"]
        for _ in 0..<8 where !picker.isHittable { app.swipeUp() }
        let choice = labels.lazy.flatMap { [picker.buttons[$0], picker.radioButtons[$0]] }
            .first { $0.isHittable }
        guard let choice else { XCTFail("The app layout option is unavailable"); return }
        choice.tap()
    }

    @MainActor
    @objc func testStartInvitedTrialGroupMuted() throws {
        try startInvitedTrialGroupMuted()
    }

    #if targetEnvironment(simulator)
    @MainActor
    @objc func testStartInvitedTrialGroupMutedInAdvanced() throws {
        let pairedMode = ProcessInfo.processInfo.environment["RIDEINTERCOM_PAIRED_DIAGNOSTICS"]
        try startInvitedTrialGroupMuted(advancedFixture: true, pairedMode: pairedMode)
    }
    #endif

    @MainActor
    private func startInvitedTrialGroupMuted(advancedFixture: Bool = false, pairedMode: String? = nil) throws {
        let app = XCUIApplication()
        let pairedReceiver = pairedMode == "1" || pairedMode == "late-join"
        #if targetEnvironment(simulator)
        // The paired runner owns and removes this Simulator after checking that the call outlives the UI test.
        defer { if !pairedReceiver { app.terminate() } }
        let trialID = UUID()
        if pairedReceiver {
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "The isolated receiver is not running")
            app.activate()
        } else {
            app.launchEnvironment = ["RIDEINTERCOM_LOCAL_TESTING": "1", "RIDEINTERCOM_ACCOUNT_FIXTURE": "signed-in",
                "RIDEINTERCOM_INTERFACE_FIXTURE": advancedFixture ? "advanced" : "standard"]
            app.launch()
        }
        #else
        let suppliedID = ProcessInfo.processInfo.environment["RIDEINTERCOM_INSTALLED_TRIAL_ID"]
        try XCTSkipIf(suppliedID == nil, "No trial invitation was scheduled for this device run")
        let trialID = try XCTUnwrap(suppliedID.flatMap(UUID.init(uuidString:)), "Invalid trial identifier")
        app.activate()
        #endif

        let end = app.buttons.matching(
            NSPredicate(format: "identifier IN %@", ["standardEndCallButton", "disconnectButton"])
        ).firstMatch
        let activeCallAccessory = app.buttons["callAccessoryOpenButton"].firstMatch
        XCTAssertFalse(end.exists || activeCallAccessory.exists, "A call is already active")
        let groupName = pairedReceiver ? "Audio E2E" : "RideCom Trial " + trialID.uuidString.prefix(8)
        FileHandle.standardOutput.write(Data("RIDE_INSTALLED_INVITE_READY\n".utf8))
        #if targetEnvironment(simulator)
        if !pairedReceiver {
            let invitation = try InvitationURLFixture.make(inviter: "trial-host-" + trialID.uuidString, name: groupName)
            XCUIDevice.shared.system.open(invitation)
        }
        #endif
        waitForTrialCall(end)
        let advanced = end.identifier == "disconnectButton"
        #if targetEnvironment(simulator)
        XCTAssertEqual(advanced, advancedFixture, "The trial opened in a different interface")
        #endif
        let title = advanced ? app.navigationBars[groupName].firstMatch : app.staticTexts[groupName].firstMatch
        XCTAssertTrue(title.exists, "The active call is not the selected trial")
        let mute = app.buttons[advanced ? "localMicrophoneMuteButton" : "standardMuteButton"].firstMatch
        XCTAssertTrue(mute.waitForExistence(timeout: 5))
        if !mute.isSelected { mute.tap() }
        let muted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: mute)
        XCTAssertEqual(XCTWaiter.wait(for: [muted], timeout: 5), .completed, "The microphone did not become muted")
        XCTAssertTrue(end.exists, "The trial call is no longer active")
        FileHandle.standardOutput.write(Data("RIDE_INSTALLED_GROUP_CALL_MUTED\n".utf8))
        #if targetEnvironment(simulator)
        if pairedMode == "1" { try verifyPairedReceiveDiagnostics(in: app) }
        #endif
    }

    @MainActor
    private func waitForTrialCall(_ end: XCUIElement) {
        let rideComAlert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts
            .containing(NSPredicate(format: "elementType == %@ AND label CONTAINS %@",
                NSNumber(value: XCUIElement.ElementType.staticText.rawValue), "RideCom"))
        let open = rideComAlert.buttons
            .matching(NSPredicate(format: "label IN %@", ["Open", "開く"])).firstMatch
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        while ProcessInfo.processInfo.systemUptime < deadline {
            if end.waitForExistence(timeout: 1) { return }
            if open.exists {
                open.tap()
                break
            }
        }
        XCTAssertTrue(end.waitForExistence(timeout: max(0, deadline - ProcessInfo.processInfo.systemUptime)),
                      "The trial invitation did not start a call")
    }

    @MainActor func confirmExternalApplicationOpen(timeout: TimeInterval) {
        let open = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons
            .matching(NSPredicate(format: "label IN %@", ["Open", "開く"])).firstMatch
        if open.waitForExistence(timeout: timeout) { open.tap() }
    }

    #if targetEnvironment(simulator)
    @MainActor
    func verifyPairedReceiveDiagnostics(in app: XCUIApplication) throws {
        app.openDiagnosticsTab()
        let rxTab = app.segmentedControls["diagnosticsPagePicker"].buttons["RX"].firstMatch
        XCTAssertTrue(rxTab.exists)
        rxTab.tap()
        let rtc = app.descendants(matching: .any)["receive-pipeline-rtc-step"].firstMatch
        let decode = app.descendants(matching: .any)["receive-pipeline-codec-step"].firstMatch
        let output = app.descendants(matching: .any)["receive-pipeline-output-step"].firstMatch
        XCTAssertTrue(decode.waitForExistence(timeout: 8))
        XCTAssertTrue(rtc.isHittable && decode.isHittable)
        let scroll = app.descendants(matching: .any)["diagnosticsScrollView"].firstMatch
        for _ in 0..<6 where !output.isHittable { scroll.swipeUp() }
        XCTAssertTrue(output.isHittable)
        FileHandle.standardOutput.write(Data("AUDIO_E2E_DIAGNOSTICS_READY\n".utf8))

        for (marker, passing) in [("FIRST_AUDIO", true), ("AUDIO_IDLE", false), ("RESUMED", true)] {
            verifyReceiveStages(rtc: rtc, decode: decode, output: output, passing: passing)
            let value = try XCTUnwrap(output.value as? String)
            let observedAt = Date().timeIntervalSince1970
            let line = "AUDIO_E2E_DIAGNOSTICS_\(marker) \(observedAt) \(value)\n"
            FileHandle.standardOutput.write(Data(line.utf8))
        }
        XCTAssertTrue(rxTab.isSelected)
        verifyPairedPeerAuthentication(in: app)
        app.segmentedControls["diagnosticsPagePicker"].buttons["RX"].firstMatch.tap()
        verifyPairedPeerIsolation(in: app)
    }

    @MainActor
    private func verifyPairedPeerAuthentication(in app: XCUIApplication) {
        let networkTab = app.segmentedControls["diagnosticsPagePicker"].buttons["Network"].firstMatch
        XCTAssertTrue(networkTab.exists)
        networkTab.tap()
        let scroll = app.descendants(matching: .any)["diagnosticsScrollView"].firstMatch
        let card = app.descendants(matching: .any)["diagnosticsPeerAuthenticationChanges"].firstMatch
        let row = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "Audio E2E b", "Authenticated", "Observed")).firstMatch
        for _ in 0..<6 where !row.isHittable { scroll.swipeUp() }
        XCTAssertTrue(card.exists)
        XCTAssertTrue(row.isHittable, "The authenticated caller and its observation time should be visible")
    }

    @MainActor
    private func verifyPairedPeerIsolation(in app: XCUIApplication) {
        verifyPeerIsolationDiagnosis("Off · bypassed", in: app)
        let toggle = app.switches["Isolate Voice From Audio E2E b"].firstMatch
        let receiveMix = app.switches["masterVoiceIsolationToggle"].firstMatch
        for (previous, setting, state) in [
            ("Bypassed", "Enabled", "On · active"), ("Enabled", "Bypassed", "Off · bypassed")
        ] {
            app.openCurrentCall()
            XCTAssertTrue(receiveMix.waitForExistence(timeout: 3))
            XCTAssertEqual(receiveMix.value as? String, "Bypassed")
            let control = toggle.switches.firstMatch
            for _ in 0..<5 where !control.isHittable { app.swipeUp() }
            XCTAssertTrue(control.isHittable)
            XCTAssertEqual(toggle.value as? String, previous)
            control.tap()
            let settingChanged = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", setting),
                                                           object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [settingChanged], timeout: 3), .completed)

            app.openDiagnosticsTab()
            let rxTab = app.segmentedControls["diagnosticsPagePicker"].buttons["RX"].firstMatch
            if !rxTab.isSelected { rxTab.tap() }
            verifyPeerIsolationDiagnosis(state, in: app)
        }
    }

    @MainActor
    private func verifyPeerIsolationDiagnosis(_ state: String, in app: XCUIApplication) {
        let details = app.descendants(matching: .any)["diagnosticsReceiveDetails"].firstMatch
        let participants = details.descendants(matching: .any)["receive-mix-topology"].firstMatch
        XCTAssertEqual(participants.value as? String, "2")
        let peer = details.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Audio E2E b, ")).firstMatch
        let applied = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                   "Connected / Last path: Local ", "Voice Isolation \(state)"), object: peer)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 5), .completed, details.debugDescription)
        let offline = details.buttons["Inviter, Offline / Path not measured, Voice Isolation Off · Not measured"]
            .firstMatch
        XCTAssertTrue(offline.exists, details.debugDescription)

        let rtc = app.descendants(matching: .any)["receive-pipeline-rtc-step"].firstMatch
        XCTAssertTrue((rtc.value as? String)?.contains("1 authenticated") == true, rtc.debugDescription)
        let mix = app.descendants(matching: .any)["receive-pipeline-master-bus-step-summary"].firstMatch
        XCTAssertTrue((mix.value as? String)?.contains("Voice Isolation Off · bypassed") == true, mix.debugDescription)
        if state == "On · active" {
            verifyPeerBus(in: app, peer: peer)
        }
    }

    @MainActor
    private func verifyPeerBus(in app: XCUIApplication, peer: XCUIElement) {
        let scroll = app.descendants(matching: .any)["diagnosticsScrollView"].firstMatch
        for _ in 0..<5 where !peer.isHittable {
            if peer.frame.minY < scroll.frame.minY { scroll.swipeDown() } else { scroll.swipeUp() }
        }
        XCTAssertTrue(peer.isHittable)
        peer.tap()
        let group = scroll.descendants(matching: .any)["receive-peer-bus"].firstMatch
        let bus = group.descendants(matching: .any)["receive-peer-bus-step"].firstMatch
        XCTAssertTrue(bus.waitForExistence(timeout: 4))
        let effect = group.descendants(matching: .any)["receive-peer-effect-stage-sound-isolation"].firstMatch
        XCTAssertTrue(effect.waitForExistence(timeout: 4))
        XCTAssertTrue((effect.value as? String)?.hasPrefix("active,") == true, effect.debugDescription)
        XCTAssertLessThan(bus.frame.minY, effect.frame.minY)
    }

    @MainActor
    private func verifyReceiveStages(rtc: XCUIElement, decode: XCUIElement, output: XCUIElement, passing: Bool) {
        let state = passing ? "Passing," : "Waiting,"
        let receipt = passing ? "Audio received" : "Audio RX idle"
        let matchesRTC = NSPredicate(format: "value BEGINSWITH %@ AND value CONTAINS %@ AND value CONTAINS %@",
                                     state, receipt, "1 authenticated")
        let matchesDecode = NSPredicate(format: "value BEGINSWITH %@ AND value CONTAINS %@", state, "Last PCM")
        let matchesOutput = NSPredicate(format: "value BEGINSWITH %@ AND value CONTAINS %@ AND value CONTAINS %@",
            state, "Last audible PCM", "Last render")
        let expectations = [XCTNSPredicateExpectation(predicate: matchesRTC, object: rtc),
                            XCTNSPredicateExpectation(predicate: matchesDecode, object: decode),
                            XCTNSPredicateExpectation(predicate: matchesOutput, object: output)]
        XCTAssertEqual(XCTWaiter.wait(for: expectations, timeout: 35), .completed,
                       "RTC RX, Decode, and Output must all show \(state) in the same authenticated call")
    }
    #endif
}
#endif
