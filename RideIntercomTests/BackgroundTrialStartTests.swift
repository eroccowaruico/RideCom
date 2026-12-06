#if os(iOS)
import AppIntents
import Foundation
import RTC
import Testing
@testable import RideIntercom

@MainActor
struct BackgroundTrialStartTests {
    @Test func backgroundStartConsumesTheAuthenticatedPermitAndStartsMutedWithoutRequestingPermission() async throws {
        let now = Date()
        let model = AppTestSupport.makeHarness(
            callAccessNow: { now }, requestMicrophoneAccess: {
                Issue.record("Background trial must not request microphone permission")
                return false
            }).viewModel
        model.setRTCTransportRoutes([.multipeer])
        let owner = testOwner(for: model)
        let id = try await prepareTrialGroup(owner)
        let background = backgroundStartIntent(owner, groupID: id)
        defer { model.disconnect() }
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        #expect(!model.isMuted)

        try await authorizeBackgroundStart(owner, groupID: id, duration: 40)
        let wrongGroup = backgroundStartIntent(owner, groupID: UUID().uuidString)
        await #expect(throws: CallIntentError.self) { _ = try await wrongGroup.perform() }
        #expect(try await background.perform().value == "started-muted")
        #expect(model.effectiveInputMuted)
        #expect(model.callDisconnectDeadline == now.addingTimeInterval(40))
        #expect(model.automaticInternetEnrollment.waitingCall == nil)
        await AppTestSupport.waitUntil { model.isAudioReady }
        #expect(model.isAudioReady)
        background.action = .end
        #expect(try await background.perform().value == "ended")
        background.action = .startMuted
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        #expect(model.activeGroupID == nil)
    }

    @Test(arguments: [CallMicrophonePermission.denied, .undetermined])
    func backgroundStartRejectsMissingPermissionWithoutMutatingSelection(permission: CallMicrophonePermission)
        async throws {
        var currentPermission = CallMicrophonePermission.granted
        let model = AppTestSupport.makeHarness(callMicrophonePermission: { currentPermission }).viewModel
        model.setRTCTransportRoutes([.multipeer])
        let owner = testOwner(for: model)
        let id = try await prepareTrialGroup(owner)
        try await authorizeBackgroundStart(owner, groupID: id)
        model.showGroupSelection()
        currentPermission = permission
        let background = backgroundStartIntent(owner, groupID: id)
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        #expect(model.activeGroupID == nil && model.selectedGroup == nil)
        #expect(!model.isMuted && !model.showsCallMicrophonePermissionAlert)
        #expect(model.callMicrophonePermissionRequest == nil)
        currentPermission = .granted
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
    }

    @Test func backgroundStartRejectsChangedRoutesOrAnInterveningCall() async throws {
        let model = AppTestSupport.makeHarness(hasInternetCallCredential: true).viewModel
        model.setRTCTransportRoutes([.multipeer])
        let owner = testOwner(for: model)
        let ordinary = try #require(model.regularGroups.first)
        let id = try await prepareTrialGroup(owner)
        let background = backgroundStartIntent(owner, groupID: id)
        defer { model.disconnect() }

        try await authorizeBackgroundStart(owner, groupID: id)
        model.setRTCTransportRoutes([.webRTC])
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        #expect(model.activeGroupID == nil && !model.isMuted)

        try await authorizeBackgroundStart(owner, groupID: id)
        try #require(model.startCallFromScreen(to: .group(ordinary.id), accountAccessID: model.accountAccessID))
        let ordinaryReference = model.currentCallReference
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        #expect(model.currentCallReference == ordinaryReference && !model.isMuted)
    }

    @Test func backgroundStartRequiresPreviouslyPreparedGroupAndInternetCredentialForInternetRoutes() async throws {
        let model = AppTestSupport.makeHarness().viewModel
        let owner = testOwner(for: model)
        let id = try await prepareTrialGroup(owner)
        let authorization = AuthorizeRideComBackgroundCallIntent()
        authorization.owner = owner
        authorization.groupID = id
        await #expect(throws: CallIntentError.self) { _ = try await authorization.perform() }
        #expect(model.automaticInternetEnrollment.waitingCall == nil && !model.isMuted)

        model.setRTCTransportRoutes([.multipeer])
        let ordinaryID = UUID()
        try #require(model.createTalkGroup(name: "RideCom Trial " + ordinaryID.uuidString.prefix(8),
                                          userIDs: [], id: ordinaryID, connectIfIdle: false))
        authorization.groupID = ordinaryID.uuidString
        await #expect(throws: CallIntentError.self) { _ = try await authorization.perform() }
        #expect(model.activeGroupID == nil && !model.isMuted)
    }

    @Test func backgroundStartRejectsChangedCredentialAndExpiredPermit() async throws {
        let model = AppTestSupport.makeHarness().viewModel
        model.setRTCTransportRoutes([.multipeer])
        let owner = testOwner(for: model)
        let id = try await prepareTrialGroup(owner)
        try await authorizeBackgroundStart(owner, groupID: id)
        let permit = try #require(owner.backgroundTestCallStart)
        owner.backgroundTestCallStart = .init(
            groupID: permit.groupID, idleReference: permit.idleReference, environment: permit.environment,
            credentialDigest: permit.credentialDigest, routes: permit.routes, duration: permit.duration, expires: .now)
        let background = backgroundStartIntent(owner, groupID: id)
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }

        try await authorizeBackgroundStart(owner, groupID: id)
        try #require(model.deleteGroup(permit.groupID))
        try #require(model.createTalkGroup(name: "RideCom Trial " + id.prefix(8),
                                          userIDs: [], id: permit.groupID, connectIfIdle: false))
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        #expect(model.activeGroupID == nil && !model.isMuted)
    }

    @Test func backgroundStartRejectsAnotherAccountAndClearsThePermitOnEnvironmentChange() async throws {
        let model = AppTestSupport.makeHarness().viewModel
        let preview = AppTestSupport.makeHarness(accountSession: model.accountSession).viewModel
        let otherAccount = AppTestSupport.makeHarness().viewModel
        model.setRTCTransportRoutes([.multipeer])
        preview.usesPreviewTrial = true
        let owner = AppCallOwner(account: model.accountSession, viewModel: model,
                                 widgetDestinationStore: .init(fileURL: nil),
                                 makePreviewViewModel: { _ in preview },
                                 trialDistribution: { _ in .testDistribution })
        let id = try await prepareTrialGroup(owner)
        try await authorizeBackgroundStart(owner, groupID: id)
        let other = testOwner(for: otherAccount)
        other.backgroundTestCallStart = owner.backgroundTestCallStart
        let wrongAccount = backgroundStartIntent(other, groupID: id)
        await #expect(throws: CallIntentError.self) { _ = try await wrongAccount.perform() }
        #expect(otherAccount.activeGroupID == nil && !otherAccount.isMuted)

        #expect(try await owner.runTestCallAction(.preview, groupID: nil, partnerID: nil) == "preview")
        #expect(owner.backgroundTestCallStart == nil)
        let background = backgroundStartIntent(owner, groupID: id)
        await #expect(throws: CallIntentError.self) { _ = try await background.perform() }
        #expect(preview.activeGroupID == nil && !preview.isMuted)
    }

    private func prepareTrialGroup(_ owner: AppCallOwner) async throws -> String {
        let id = UUID().uuidString
        #expect(try await owner.runTestCallAction(.prepareGroup, groupID: id, partnerID: nil) == "prepared")
        return id
    }

    private func authorizeBackgroundStart(_ owner: AppCallOwner, groupID: String, duration: Int? = nil) async throws {
        let authorization = AuthorizeRideComBackgroundCallIntent()
        authorization.owner = owner
        authorization.groupID = groupID
        authorization.duration = duration
        #expect(try await authorization.perform().value == "start-authorized")
    }

    private func backgroundStartIntent(_ owner: AppCallOwner, groupID: String) -> RunRideComBackgroundTestActionIntent {
        let background = RunRideComBackgroundTestActionIntent()
        background.owner = owner
        background.groupID = groupID
        background.action = .startMuted
        return background
    }

    private func testOwner(for model: IntercomViewModel) -> AppCallOwner {
        AppCallOwner(account: model.accountSession, viewModel: model,
                     widgetDestinationStore: .init(fileURL: nil), trialDistribution: { _ in .testDistribution })
    }
}
#endif
