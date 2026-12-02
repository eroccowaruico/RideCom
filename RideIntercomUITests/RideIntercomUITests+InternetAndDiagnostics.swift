import XCTest

extension RideIntercomUITests {
    #if os(iOS)
    @MainActor
    @objc
    func testJapaneseDiagnosticsShowVoiceIsolationInEnglish() {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launch()
        openDiagnosticsTab()
        selectDiagnosticsPage("TX")
        let transmit = app.descendants(matching: .any)["pipeline-isolation-step"].firstMatch
        XCTAssertTrue(transmit.waitForExistence(timeout: 3))
        XCTAssertEqual(transmit.value as? String, "Idle, On · Not measured")

        selectDiagnosticsPage("RX")
        let participants = app.descendants(matching: .any)["receive-mix-topology"].firstMatch
        XCTAssertEqual(participants.label, "Participants")
        XCTAssertEqual(participants.value as? String, "0")
        let receive = app.descendants(matching: .any)["receive-pipeline-master-bus-step-summary"].firstMatch
        let scroll = app.descendants(matching: .any)["diagnosticsScrollView"].firstMatch
        for _ in 0..<6 where !receive.isHittable { scroll.swipeUp() }
        XCTAssertTrue(receive.isHittable)
        XCTAssertTrue((receive.value as? String)?.contains("Voice Isolation Off · Not measured") == true,
                      receive.debugDescription)
        attachScreen("English Advanced diagnostics in Japanese")
    }
    #endif

    @MainActor
    @objc
    func testInternetCredentialValidationKeepsTabsUsable() {
        #if os(iOS)
        app.open(URL(string: "rideintercom://join?token=invalid")!)
        XCTAssertTrue(app.descendants(matching: .any)["groupErrorLabel"].firstMatch.waitForExistence(timeout: 5))
        #endif
        checkInternetSettingsUsesAppleWithoutManualCredentials()
        openGroupsTab()
        openSettingsTab()
        revealSettingsControl(app.buttons["configureInternetConnection"])
        let internet = app.switches["Internet"].firstMatch
        revealSettingsControl(internet)
        if internet.value as? String == "0" {
            internet.switches.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let local = app.switches["Local Network"].firstMatch
        let original = local.value as? String
        if original == "1" {
            local.switches.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertEqual(local.value as? String, "0")
        // Internet-only uses the same controls, even before credentials are configured.
        openGroupsTab()
        createTalkGroupAndOpenCall()
        XCTAssertTrue(app.sliders["masterOutputSlider"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["localMicrophoneMeter"].exists)
        XCTAssertFalse(app.staticTexts["Native audio — meter unavailable"].exists)
        attachScreen("Internet Shared Audio Controls")
        openSettingsTab()
        revealSettingsControl(local)
        if original == "1" {
            local.switches.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertEqual(local.value as? String, original)
    }

    @MainActor
    @objc
    func testAdaptivePipelineStateIsReadableWithoutColor() {
        openDiagnosticsTab()
        selectDiagnosticsPage("TX")
        let row = app.descendants(matching: .any)["pipeline-session-step"].firstMatch
        for _ in 0..<30 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isHittable)
        XCTAssertTrue(row.label.contains("Session"))
        let value = row.value as? String ?? ""
        XCTAssertTrue(["Idle, ", "Waiting, ", "Passing, ", "Blocked, "].contains { value.hasPrefix($0) }, value)
        XCTAssertGreaterThan(value.split(separator: ",", maxSplits: 1).last?.count ?? 0, 0)
        attachScreen("Pipeline state at accessibility text size")
    }

    @MainActor
    @objc
    func testAdaptiveDiagnosticsAndConfigurationRemainReachable() {
        openDiagnosticsTab()
        selectDiagnosticsPage("Applied")
        let status = app.staticTexts["internetServiceCheckStatus"]
        for _ in 0..<8 where !status.isHittable { app.swipeUp() }
        XCTAssertTrue(status.exists)
        XCTAssertEqual(status.label, "Device registration required for Internet calling.")
        XCTAssertTrue(app.buttons["checkInternetService"].exists)
        XCTAssertFalse(app.buttons["checkInternetService"].isEnabled)
        selectDiagnosticsPage("Network")
        let network = app.staticTexts["networkDiagnosticsSummary"]
        XCTAssertTrue(network.waitForExistence(timeout: 3))
        XCTAssertTrue(network.isHittable, network.debugDescription)
        XCTAssertTrue(network.label.contains("Not measured"))
        let peers = app.descendants(matching: .any)["diagnosticsNetworkLocalObservedPeers"].firstMatch
        XCTAssertTrue(peers.waitForExistence(timeout: 3))
        XCTAssertEqual(peers.label, "Observed peers, Not measured")
        attachScreen("Diagnostics Large Text Dark")
        openSettingsTab()
        let configure = app.buttons["configureInternetConnection"]
        revealSettingsControl(configure)
        configure.tap()
        XCTAssertTrue(app.buttons["prepareInternetAppleSignIn"].waitForExistence(timeout: 3))
        #if os(iOS)
        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { [unowned self] _, _ in
            self.app.frame.width > self.app.frame.height && self.app.buttons["closeInternetConnection"].isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 5), .completed)
        #endif
        XCTAssertTrue(app.buttons["closeInternetConnection"].waitForExistence(timeout: 3))
        let prepare = app.buttons["prepareInternetAppleSignIn"]
        XCTAssertTrue(prepare.isHittable)
        XCTAssertFalse(app.textFields["internetWorkerURL"].exists)
        attachScreen("Internet Settings Landscape Large Text")
        app.buttons["closeInternetConnection"].tap()
        #if os(iOS)
        XCUIDevice.shared.orientation = .portrait
        #endif
        openGroupsTab()
        XCTAssertTrue(waitForVisibleRoot(in: app))
    }

    #if os(iOS)
    @MainActor
    @objc
    func testReceiveMixShowsLiveIsolationAcrossCallSettings() {
        createTalkGroupAndOpenCall(handlesMicrophonePrompt: true)
        let isolation = app.switches["masterVoiceIsolationToggle"].firstMatch
        XCTAssertTrue(isolation.waitForExistence(timeout: 3))
        XCTAssertEqual(isolation.value as? String, "Bypassed")
        verifyReceiveMixIsolation("Off · bypassed")

        for (setting, state) in [("Enabled", "On · active"), ("Bypassed", "Off · bypassed")] {
            app.openCurrentCall()
            for _ in 0..<4 where !isolation.isHittable { app.swipeUp() }
            XCTAssertTrue(isolation.isHittable)
            isolation.switches.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertEqual(isolation.value as? String, setting)
            verifyReceiveMixIsolation(state)
            attachScreen("Live receive master isolation \(state)")
        }
    }

    private func verifyReceiveMixIsolation(_ state: String) {
        openDiagnosticsTab()
        selectDiagnosticsPage("RX")
        let row = app.descendants(matching: .any)["receive-pipeline-master-bus-step-summary"].firstMatch
        let scroll = app.descendants(matching: .any)["diagnosticsScrollView"].firstMatch
        for _ in 0..<6 where !row.isHittable { scroll.swipeUp() }
        XCTAssertTrue(row.isHittable)
        let applied = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "Voice Isolation \(state)"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 15), .completed, row.debugDescription)
        XCTAssertEqual(app.buttons["callAccessoryOpenButton"].firstMatch.label, "Talk Group, Connecting")
    }
    #endif

    func openInternetSettings() {
        openSettingsTab()
        let configure = app.buttons["configureInternetConnection"]
        revealSettingsControl(configure)
        XCTAssertTrue(configure.isHittable)
        configure.tap()
    }

    private func checkInternetSettingsUsesAppleWithoutManualCredentials() {
        openInternetSettings()
        let prepare = app.buttons["prepareInternetAppleSignIn"]
        XCTAssertTrue(prepare.waitForExistence(timeout: 3))
        XCTAssertFalse(app.textFields["internetWorkerURL"].exists)
        XCTAssertFalse(app.secureTextFields["internetDeviceToken"].exists)
        app.buttons["closeInternetConnection"].tap()
        XCTAssertTrue(prepare.waitForNonExistence(timeout: 5))
    }

    func checkSettingsChangesPersistAcrossTabs() {
        openSettingsTab()
        attachScreen("Settings before edits")
        let local = app.switches["Local Network"].firstMatch
        let internet = app.switches["Internet"].firstMatch
        revealSettingsControl(local)
        revealSettingsControl(internet)
        if internet.value as? String == "0" {
            internet.switches.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let original = local.value as? String
        local.switches.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertNotEqual(local.value as? String, original)
        XCTAssertFalse(internet.isEnabled) // The remaining route cannot be disabled.
        openGroupsTab()
        openSettingsTab()
        XCTAssertNotEqual(local.value as? String, original)
        local.switches.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertEqual(local.value as? String, original)
        let isolation = revealTransmitIsolationToggle()
        XCTAssertTrue(isolation.waitForExistence(timeout: 3))
        let originalIsolation = isolation.value as? String
        isolation.switches.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertNotEqual(isolation.value as? String, originalIsolation)
        openGroupsTab()
        openSettingsTab()
        let retainedIsolation = revealTransmitIsolationToggle()
        XCTAssertNotEqual(retainedIsolation.value as? String, originalIsolation)
        retainedIsolation.switches.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertEqual(retainedIsolation.value as? String, originalIsolation)
        revealSettingsPanelIfNeeded(identifier: "transmitCodecPanel")
        let codec = app.segmentedControls.containing(.button, identifier: "PCM 16-bit").firstMatch
        for _ in 0..<6 where !codec.buttons["Opus"].isHittable {
            app.descendants(matching: .any)["settingsScrollView"].firstMatch.swipeUp()
        }
        codec.buttons["Opus"].tap()
        XCTAssertTrue(codec.buttons["Opus"].isSelected)
        codec.buttons["PCM 16-bit"].tap()
        XCTAssertTrue(codec.buttons["PCM 16-bit"].isSelected)
    }

    private func revealTransmitIsolationToggle() -> XCUIElement {
        let toggle = app.switches["Transmit Voice Isolation Effect"].firstMatch
        revealSettingsControl(toggle)
        return toggle
    }
}
