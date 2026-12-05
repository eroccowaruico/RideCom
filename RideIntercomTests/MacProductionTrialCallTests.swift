#if os(macOS) && DEBUG
import CallControl
import Foundation
import RTC
import Testing
@testable import RideIntercom

@MainActor
struct MacProductionTrialCallTests {
    @Test func joinsOnlyTheIssuedGroupWithMuteAndAnExpiryBound() throws {
        let id = UUID()
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let harness = try makeHarness(id: id, now: now)
        let model = harness.viewModel
        defer { model.disconnect() }
        #expect(MacProductionTrialCall.start(id: UUID(), in: model, now: now) == nil)
        #expect(!model.isMuted)
        #expect(harness.callSession.connectCallCount == 0)

        let call = try #require(MacProductionTrialCall.start(id: id, in: model, now: now))
        #expect(call.groupID == id)
        #expect(model.isMuted)
        #expect(harness.callSession.localMuteValues.last == true)
        #expect(model.callDisconnectDeadline == now.addingTimeInterval(30))
        #expect(MacProductionTrialCall.start(id: id, in: model, now: now) == nil)
    }

    @Test func refusesAnExpiredInvitationBeforeStartingAnyCall() throws {
        let id = UUID()
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let harness = try makeHarness(id: id, now: now)
        defer { harness.viewModel.disconnect() }
        #expect(MacProductionTrialCall.start(id: id, in: harness.viewModel, now: now.addingTimeInterval(30)) == nil)
        #expect(harness.callSession.connectCallCount == 0)
        #expect(!harness.viewModel.isMuted)
    }

    @Test func reportsOnlyTheCurrentTrialsFixedNetworkResults() throws {
        let id = UUID()
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let harness = try makeHarness(id: id, now: now)
        let model = harness.viewModel
        defer { model.disconnect() }
        let idle = model.currentCallReference
        let trial = try #require(MacProductionTrialCall.start(id: id, in: model, now: now))
        #expect(MacProductionTrialCall.networkResult(in: model, for: trial) == nil)
        let expected = [
            "Call join · HTTP 502 · create_session": "join502.createSession",
            "Call join · HTTP 502 · create_session · authorization_rejected":
                "join502.createSession.authorization_rejected",
            "Call join · HTTP 502 · create_session · timeout": "join502.createSession.timeout",
            "Call join · HTTP 502 · persist_member": "join502.persistMember",
            "Call join · HTTP 502 · establish_data_channel": "join502.establishDataChannel",
            "Call join · HTTP 502 · persist_channels": "join502.persistChannels",
            "Call join · HTTP 502": "join502.stageUnobserved"
        ]
        for (reason, result) in expected {
            model.internetTransportFailure = .retrying(reason)
            #expect(MacProductionTrialCall.networkResult(in: model, for: trial) == result)
            #expect(MacProductionTrialCall.networkResult(in: model, for: idle) == nil)
        }
        model.internetTransportFailure = .retrying("Call join · HTTP 502 · response-detail")
        #expect(MacProductionTrialCall.networkResult(in: model, for: trial) == nil)
        model.internetTransportFailure = .retrying("Call join · HTTP 502 · create_session · response-detail")
        #expect(MacProductionTrialCall.networkResult(in: model, for: trial) == nil)
        model.callNetworkObservations.routeAvailability = .init(routes: [.webRTC], changedAt: [:])
        #expect(MacProductionTrialCall.networkResult(in: model, for: trial) == "transportConnected")
        model.disconnect()
        #expect(MacProductionTrialCall.networkResult(in: model, for: trial) == nil)
    }

    private func makeHarness(id: UUID, now: Date) throws -> AppTestSupport.Harness {
        let group = try IntercomGroup(id: id, name: "RideCom Trial " + id.uuidString.prefix(8),
                                     members: [.init(id: "local", displayName: "Test")], accessSecret: "test-key")
        let harness = AppTestSupport.makeHarness(
            groups: [group], hasInternetCallCredential: true, localMemberID: "local", callAccessNow: { now })
        let model = harness.viewModel
        model.setRTCTransportRoutes([.webRTC])
        let savedKey = try model.groupRepository.credential(for: id)
        let key = try #require(savedKey)
        let token = try GroupInviteToken.make(authority: testInvitationAuthority(), signer: testIdentitySigner("local"),
            credential: key, groupName: group.name, inviterMemberID: "local", issuedAt: now.timeIntervalSince1970,
            expiresAt: now.addingTimeInterval(30).timeIntervalSince1970)
        try model.groupRepository.rememberIssuedOrdinaryGroupInvitation(
            #require(token.directInvitation?.context), now: now.timeIntervalSince1970)
        return harness
    }
}
#endif
