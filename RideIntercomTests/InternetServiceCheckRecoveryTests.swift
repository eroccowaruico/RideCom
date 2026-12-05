import Foundation
import RTC
import Testing
@testable import RideIntercom

extension InternetAccountTests {
    enum ServiceCheckOutcome: CaseIterable {
        case idleRejection, activeRejection, unavailable

        var status: Int { self == .unavailable ? 503 : 401 }
    }

    @Test(arguments: ServiceCheckOutcome.allCases)
    func statusCheckRecoversOnlyTheIdleRejectedCredential(outcome: ServiceCheckOutcome) async throws {
        let account = AccountFixture()
        let fixture = InternetAccountTestFixture()
        defer { account.remove(); fixture.remove() }
        _ = try completeOrdinarySignIn(account.session)
        let harness = try makeAutomaticEnrollmentHarness(account.session, fixture: fixture)
        let model = harness.viewModel
        defer { model.disconnect() }
        let session = AccountHTTPStub.makeSession(deviceID: fixture.deviceID)
        model.automaticInternetEnrollment.client = .init(session: session)
        let old = "fixture-rejected"
        try model.saveInternetConnection(url: "https://account.test", token: old)
        model.setRTCTransportRoutes([.webRTC])
        model.groupDeliveryNetworkPathChanged(isAvailable: true)
        let before = try #require(try model.internetSettingsStore.load())
        if outcome == .activeRejection {
            let group = try #require(model.groups.first)
            try #require(model.startCall(to: .group(group.id), accountAccessID: model.accountAccessID))
            let peer = try #require(group.members.first { $0.id != model.localMemberIdentity.memberID })
            harness.callSession.authenticate([peer.id], route: .webRTC)
            #expect(model.setCallMuted(true, for: model.currentCallReference))
        }
        let call = model.currentCallReference
        let deadline = model.callDisconnectDeadline
        let disconnects = harness.callSession.disconnectCallCount
        let peers = model.authenticatedPeerIDs
        AccountHTTPStub.respond(status: outcome.status, path: "/api/status")

        await model.checkInternetService(session: session)

        let result = try #require(model.internetServiceCheckResult)
        #expect(result.outcome == (outcome == .unavailable ? .failed : .rejected))
        if outcome == .idleRejection {
            let enrollment = try #require(model.automaticInternetEnrollment.task)
            await enrollment.value
            #expect(model.hasInternetCredentials)
            #expect(try model.internetSettingsStore.load()?.accessToken != old)
            #expect(model.internetServiceCheckResult?.statusIdentifier == result.statusIdentifier)
            #expect(AccountHTTPStub.requests.map { $0.url?.lastPathComponent }
                == ["status", "challenge", "session", "identity"])
            AccountHTTPStub.respond(status: 200, path: "/api/status")
            await model.checkInternetService(session: session)
            #expect(model.internetServiceCheckResult?.outcome == .authorized)
            #expect(model.internetServiceCheckResult?.statusIdentifier != result.statusIdentifier)
        } else {
            #expect(model.automaticInternetEnrollment.task == nil)
            #expect(try model.internetSettingsStore.load() == before)
            #expect(AccountHTTPStub.requests.map { $0.url?.path } == ["/api/status"])
            #expect(model.currentCallReference == call && model.callDisconnectDeadline == deadline)
            #expect(model.authenticatedPeerIDs == peers && harness.callSession.disconnectCallCount == disconnects)
            if outcome == .activeRejection { #expect(model.isMuted) }
        }
    }
}
