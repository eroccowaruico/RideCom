import AppIntents
import Foundation
import RTC
import Testing
@testable import RideIntercom

@MainActor
struct InternetTrialEnvironmentTests {
    #if os(iOS)
    @Test func backgroundTestIntentKeepsTheForegroundAuthenticationBoundary() {
        #expect(RunRideComBackgroundTestActionIntent.supportedModes == .background)
        #expect(RunRideComBackgroundTestActionIntent.authenticationPolicy == .alwaysAllowed)
        #expect(RunRideComTestActionIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(AuthorizeRideComBackgroundCallIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(AuthorizeRideComBackgroundCallIntent.supportedModes == .foreground(.immediate))
        #expect(MakeRideComTestInvitationIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(OpenRideComTestInvitationIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(Set(TestCallBackgroundAction.caseDisplayRepresentations.keys.map(\.rawValue))
            == ["readRoutes", "startMuted", "status", "progress", "mute", "end"])
    }

    @Test func testActionsKeepTheLayoutAndCannotControlAnOrdinaryCall() async throws {
        let initial = AppTestSupport.makeHarness().viewModel
        let preview = AppTestSupport.makeHarness(accountSession: initial.accountSession).viewModel
        preview.usesPreviewTrial = true
        let owner = AppCallOwner(account: initial.accountSession, viewModel: initial,
                                 widgetDestinationStore: .init(fileURL: nil),
                                 makePreviewViewModel: { _ in preview },
                                 trialDistribution: { _ in .testDistribution })
        initial.setInterfaceMode(.standard)
        #expect(try await owner.runTestCallAction(.preview, groupID: nil, partnerID: nil) == "preview")
        #expect(preview.interfaceMode == .standard)
        let ordinary = try #require(preview.regularGroups.first)
        let background = RunRideComBackgroundTestActionIntent()
        background.owner = owner
        background.action = .readRoutes
        #expect(try await background.perform().value == "allRoutes")
        await #expect(throws: CallIntentError.self) {
            _ = try await owner.runTestCallAction(.removeGroup, groupID: ordinary.id.uuidString, partnerID: nil)
        }
        let id = UUID().uuidString
        await #expect(throws: CallIntentError.self) {
            _ = try await owner.runTestCallAction(.prepareGroup, groupID: id, partnerID: nil, authorize: { false })
        }
        #expect(!preview.regularGroups.contains { $0.id.uuidString == id })
        #expect(try await owner.runTestCallAction(.prepareGroup, groupID: id, partnerID: nil) == "prepared")
        background.groupID = id
        background.action = .status
        #expect(try await owner.runTestCallAction(.status, groupID: id, partnerID: nil) == "idle")
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        await #expect(throws: CallIntentError.self) {
            _ = try await owner.runTestCallAction(.startMuted, groupID: id, partnerID: nil, duration: 601)
        }
        #expect(try await owner.runTestCallAction(.startMuted, groupID: id, partnerID: nil) == "started-muted")
        background.action = .status
        #expect(try await background.perform().value == "waiting")
        background.owner = testOwner(for: preview)
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        background.owner = owner
        #expect(preview.effectiveInputMuted)
        await #expect(throws: CallIntentError.self) {
            _ = try await owner.runTestCallAction(.internetOnly, groupID: nil, partnerID: nil)
        }
        #expect(try await owner.runTestCallAction(.unmute, groupID: id, partnerID: nil) == "unmuted")
        #expect(!preview.effectiveInputMuted)
        background.action = .mute
        #expect(try await background.perform().value == "muted")
        #expect(preview.effectiveInputMuted)
        background.action = .end
        #expect(try await background.perform().value == "ended")
        #expect(try await owner.runTestCallAction(.removeGroup, groupID: id, partnerID: nil) == "removed")
    }

    @Test func backgroundTestIntentRejectsOrdinaryStartsForTheSameNamedGroup() async throws {
        let model = AppTestSupport.makeHarness().viewModel
        let owner = testOwner(for: model)
        let id = UUID()
        let name = "RideCom Trial " + id.uuidString.prefix(8)
        try #require(model.createTalkGroup(name: name, userIDs: [], id: id, connectIfIdle: false))
        defer { model.disconnect() }

        let background = RunRideComBackgroundTestActionIntent()
        background.owner = owner
        background.groupID = id.uuidString
        #expect(try await owner.runTestCallAction(.prepareGroup, groupID: id.uuidString, partnerID: nil) == "prepared")
        #expect(try await owner.runTestCallAction(.startMuted, groupID: id.uuidString, partnerID: nil)
            == "started-muted")
        background.action = .status
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        #expect(try await owner.runTestCallAction(.end, groupID: id.uuidString, partnerID: nil) == "ended")

        for startedByTrial in [false, true] {
            if startedByTrial {
                try #require(model.deleteGroup(id))
                #expect(try await owner.runTestCallAction(.prepareGroup, groupID: id.uuidString, partnerID: nil)
                    == "prepared")
                #expect(try await owner.runTestCallAction(.startMuted, groupID: id.uuidString, partnerID: nil)
                    == "started-muted")
                background.action = .status
                #expect(try await background.perform().value == "waiting")
                #expect(try await owner.runTestCallAction(.end, groupID: id.uuidString, partnerID: nil) == "ended")
            }
            try #require(model.startCallFromScreen(to: .group(id), accountAccessID: model.accountAccessID))
            let reference = model.currentCallReference
            try #require(model.setCallMuted(false, for: reference))
            for action: TestCallBackgroundAction in [.status, .progress, .mute, .end] {
                background.action = action
                await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
            }
            #expect(model.currentCallReference == reference)
            #expect(!model.effectiveInputMuted)
            model.disconnect()
        }
        try #require(model.deleteGroup(id))
        try #require(model.createTalkGroup(name: name, userIDs: [], id: id, connectIfIdle: false))
        #expect(try await owner.runTestCallAction(.startMuted, groupID: id.uuidString, partnerID: nil)
            == "started-muted")
        background.action = .status
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
    }

    @Test func testActionsRejectStandardDistributionsBeforeChangingState() async {
        let model = AppTestSupport.makeHarness().viewModel
        let owner = AppCallOwner(account: model.accountSession, viewModel: model,
                                 widgetDestinationStore: .init(fileURL: nil),
                                 trialDistribution: { _ in .standard })
        let count = model.groups.count
        let background = RunRideComBackgroundTestActionIntent()
        background.owner = owner
        background.action = .readRoutes
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        background.action = .progress
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        await #expect(throws: CallIntentError.self) {
            _ = try await owner.runTestCallAction(.prepareGroup, groupID: UUID().uuidString, partnerID: nil)
        }
        #expect(model.groups.count == count)
    }

    @Test(arguments: [false, true])
    func invitationIntentsRequireTheSameEnvironmentAndADifferentAccount(previewSends: Bool) async throws {
        let production = AccountCallFixture(origin: "https://production.test")
        let preview = AccountCallFixture(origin: "https://preview.test")
        defer { production.disconnect(); preview.disconnect() }
        let sendingEnvironment = previewSends ? preview : production
        let otherEnvironment = previewSends ? production : preview
        let sender = try sendingEnvironment.peer("trial-sender", account: "a").viewModel
        let recipient = try sendingEnvironment.peer("trial-recipient", account: "b").viewModel
        let other = try otherEnvironment.peer("trial-other-environment", account: "b").viewModel
        let sameAccount = try sendingEnvironment.peer("trial-senders-other-device", account: "a").viewModel

        let id = UUID()
        let senderOwner = testOwner(for: sender)
        let prepare = RunRideComTestActionIntent()
        prepare.owner = senderOwner
        prepare.action = .prepareGroup
        prepare.groupID = id.uuidString
        #expect(try await prepare.perform().value == "prepared")
        #expect(sender.activeGroupID == nil)

        let make = MakeRideComTestInvitationIntent()
        make.owner = senderOwner
        make.groupID = id.uuidString
        let file = try #require(try await make.perform().value)
        for blocked in [other, sameAccount] {
            let open = OpenRideComTestInvitationIntent()
            open.owner = testOwner(for: blocked)
            open.invitation = file
            await #expect(throws: CallIntentError.self) { _ = try await open.perform() }
            #expect(blocked.groups.isEmpty)
            #expect(blocked.activeGroupID == nil)
        }
        let recipientOwner = testOwner(for: recipient)
        await #expect(throws: CallIntentError.self) {
            _ = try await recipientOwner.openTestInvitation(file.data, authorize: { false })
        }
        #expect(recipient.groups.isEmpty)
        let open = OpenRideComTestInvitationIntent()
        open.owner = recipientOwner
        open.invitation = file
        #expect(try await open.perform().value == "saved")
        #expect(recipient.regularGroups.map(\.id) == [id])
        #expect(recipient.activeGroupID == nil)
        let start = RunRideComTestActionIntent()
        start.owner = recipientOwner
        start.action = .startMuted
        start.groupID = id.uuidString
        #expect(try await start.perform().value == "started-muted")
        let background = RunRideComBackgroundTestActionIntent()
        background.owner = recipientOwner
        background.action = .end
        background.groupID = id.uuidString
        #expect(try await background.perform().value == "ended")
    }

    private func testOwner(for model: IntercomViewModel) -> AppCallOwner {
        AppCallOwner(account: model.accountSession, viewModel: model,
                     widgetDestinationStore: .init(fileURL: nil), trialDistribution: { _ in .testDistribution })
    }
    #endif

    @Test func previewTrialUsesItsOwnRegistrationAndRejectsOtherOrigins() throws {
        let keychain = DictionaryKeychain()
        let scope = "preview-trial-\(UUID())"
        let production = InternetConnectionSettingsStore(
            keychain: keychain, namespace: scope, fixedWorkerOrigin: InternetConnectionSettingsStore.productionOrigin)
        let preview = InternetConnectionSettingsStore.makeForCurrentProcess(
            keychain: keychain, namespace: scope + ".PreviewTrial", info: [:], environment: [:],
            usesPreviewTrial: true)
        let productionURL = InternetConnectionSettingsStore.productionOrigin.absoluteString
        let previewURL = InternetConnectionSettingsStore.previewOrigin.absoluteString
        try production.save(url: productionURL, token: "prod-test")
        #expect(try preview.load() == nil)
        #expect(throws: InternetConnectionSettingsStore.ValidationError.self) {
            try preview.save(url: productionURL, token: "prod-test")
        }
        try preview.save(url: previewURL, token: "prev-test")
        #expect(try preview.load()?.workerURL.absoluteString == previewURL)
        #expect(try preview.load()?.accessToken == "prev-test")
        #expect(try production.load()?.accessToken == "prod-test")
    }

    @Test func returningFromPreviewKeepsTheNativeLoginAndRejectsAnActiveCall() async throws {
        let initial = AppTestSupport.makeHarness().viewModel
        let account = initial.accountSession
        let trialGroup = try IntercomGroup(name: "Preview group",
            members: [.init(id: "preview-member", displayName: "Tester")], accessSecret: "preview-group-fixture")
        let preview = AppTestSupport.makeHarness(accountSession: account, groups: [trialGroup]).viewModel
        preview.usesPreviewTrial = true
        let production = AppTestSupport.makeHarness(accountSession: account).viewModel
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let widget = WidgetDestinationStore(fileURL: directory.appendingPathComponent("destinations.json"))
        var distribution: StoreDistributionAccess = .testDistribution
        let owner = AppCallOwner(account: account, viewModel: initial, widgetDestinationStore: widget,
            makePreviewViewModel: { _ in preview },
            trialDistribution: { _ in distribution }, makeViewModel: { _ in production })
        #expect(widget.readSnapshot()?.destinations.isEmpty == false)
        #expect(owner.showsInternetTrialEnvironment)
        owner.setInternetTrialEnvironment(.preview)
        #expect(owner.viewModel === initial)
        initial.setInterfaceMode(.advanced)
        owner.setInternetTrialEnvironment(.preview)
        #expect(owner.viewModel === preview)
        #expect(owner.internetTrialEnvironment == .preview)
        #expect(!initial.hasCurrentAccountAccess && preview.hasCurrentAccountAccess)
        #expect(!preview.permitsNotificationInternet)
        #expect(owner.callTargets.isEmpty)
        await AppTestSupport.waitUntil { widget.readSnapshot()?.destinations.isEmpty == true }
        #expect(widget.readSnapshot()?.destinations.isEmpty == true)
        let group = try #require(preview.regularGroups.first)
        try #require(preview.startCall(to: .group(group.id), accountAccessID: preview.accountAccessID))
        owner.setInternetTrialEnvironment(.production)
        #expect(owner.viewModel === preview)
        #expect(preview.activeGroupID == group.id)
        preview.disconnect()
        distribution = .standard
        owner.setInternetTrialEnvironment(.production)
        #expect(owner.viewModel === production)
        #expect(owner.internetTrialEnvironment == .production)
        #expect(production.accountSession === account && production.hasCurrentAccountAccess)
        #expect(!preview.hasCurrentAccountAccess)
        await AppTestSupport.waitUntil { widget.readSnapshot()?.destinations.isEmpty == false }
        #expect(widget.readSnapshot()?.destinations.contains(where: { $0.name == trialGroup.name }) == false)
        #expect(widget.readSnapshot()?.destinations.isEmpty == false)
        #expect(!owner.showsInternetTrialEnvironment)
        owner.setInternetTrialEnvironment(.preview)
        #expect(owner.viewModel === production)
    }
}

extension InternetTrialEnvironmentTests {
    #if os(iOS)
    @Test func backgroundProgressReadsOnlyTheOwnersCurrentTrialCall() async throws {
        #expect(TestCallAction(rawValue: "progress") == nil)
        let model = AppTestSupport.makeHarness().viewModel
        defer { model.disconnect() }
        let owner = testOwner(for: model)
        let id = UUID().uuidString
        let intent = RunRideComBackgroundTestActionIntent()
        intent.owner = owner
        intent.action = .progress
        intent.groupID = id

        #expect(try await owner.runTestCallAction(.prepareGroup, groupID: id, partnerID: nil) == "prepared")
        await #expect(throws: CallIntentError.self) { _ = try await intent.perform() }
        #expect(try await owner.runTestCallAction(.startMuted, groupID: id, partnerID: nil) == "started-muted")
        let reference = model.currentCallReference
        #expect(try await intent.perform().value == model.trialCallProgress)
        #expect(model.currentCallReference == reference)
        #expect(model.effectiveInputMuted)

        intent.groupID = UUID().uuidString
        await #expect(throws: CallIntentError.self) { _ = try await intent.perform() }
        intent.groupID = id
        intent.owner = testOwner(for: model)
        await #expect(throws: CallIntentError.self) { _ = try await intent.perform() }
    }
    #endif

    @Test func trialProgressSeparatesRouteGroupAuthenticationIdentityAndMedia() throws {
        let model = AppTestSupport.makeHarness(
            enforceCallAccess: true, callAccessNow: { Date(timeIntervalSince1970: 100) }).viewModel
        let group = try #require(model.groups.first)
        let peer = try #require(group.members.first { $0.id != model.localMemberIdentity.memberID })
        model.activeGroupID = group.id
        defer { model.disconnect() }
        #expect(model.trialCallProgress
            == "route=none group=waiting identity=waiting access=waiting audio=waiting media=waiting")

        model.callNetworkObservations.routeAvailability = .init(routes: [.multipeer], changedAt: [:])
        #expect(model.trialCallProgress
            == "route=nearby group=waiting identity=waiting access=waiting audio=waiting media=waiting")

        model.callNetworkObservations.routeAvailability = .init(routes: [.webRTC], changedAt: [:])
        model.authenticatedPeerIDs = [peer.id]
        #expect(model.trialCallProgress
            == "route=internet group=authenticated identity=waiting access=waiting audio=waiting media=waiting")

        let profile = try testVerifiedPeerProfile(groupID: group.id, memberID: peer.id, displayName: "Synthetic Rider")
        model.peerProfiles[peer.id] = PeerProfileState(verified: profile)
        #expect(model.trialCallProgress
            == "route=internet group=authenticated identity=waiting access=waiting audio=waiting media=waiting")
        model.peerProfiles[peer.id] = PeerProfileState(membershipID: UUID(), verified: profile)
        #expect(model.trialCallProgress
            == "route=internet group=authenticated identity=verified access=waiting audio=waiting media=waiting")

        model.callAccessState.mergeStart(99, now: 100)
        #expect(model.trialCallProgress
            == "route=internet group=authenticated identity=verified access=allowed audio=waiting media=waiting")
        _ = model.callAccessState.establish(now: 100, sponsored: true, remoteEstablished: false, mediaReady: true)
        model.isAudioReady = true
        #expect(model.trialCallProgress
            == "route=internet group=authenticated identity=verified access=established audio=ready media=waiting")
        model.isCallMediaStarted = true
        model.callNetworkObservations.routeAvailability = .init(routes: [.multipeer, .webRTC], changedAt: [:])
        #expect(model.trialCallProgress
            == "route=both group=authenticated identity=verified access=established audio=ready media=started")
    }
}
