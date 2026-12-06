import AudioCore
import Foundation
import RTC
import Testing
@testable import RideIntercom

extension RegularGroupRepresentativeTests {
    @Test func threeDevicesOfOnePersonCanExchangeMediaWithAnotherPersonWithoutAddingPeople() async throws {
        let fixture = AccountCallFixture()
        defer { fixture.disconnect() }
        let outside = try fixture.peer("rider-b", account: "b")
        let samePerson = try (1...3).map { try fixture.peer("rider-a-\($0)", account: "a") }
        let peers = [outside] + samePerson
        for peer in peers {
            peer.viewModel.allowsNearbyGroupDelivery = false
            peer.viewModel.setRTCTransportRoutes([.webRTC])
        }
        let groupID = try makeSharedGroup(ownedBy: outside, others: samePerson)
        try connectAndVerifyGroup(fixture, peers: peers, groupID: groupID)
        await AppTestSupport.waitUntil { peers.allSatisfy { $0.viewModel.isAudioReady } }

        let outsiderID = outside.viewModel.localMemberIdentity.memberID
        let ownDevices = Set(samePerson.map { $0.viewModel.localMemberIdentity.memberID })
        let representative = try #require(samePerson.first?.viewModel.localMemberIdentity.memberID)
        let outsideModel = outside.viewModel
        let outsideRecipients = try mediaPeers(outside)
        #expect(outsideRecipients == ownDevices)
        let onlyOneRemoteRepresentative = Set(outsideModel.currentRepresentativeProfiles.keys) == [representative]
        #expect(onlyOneRemoteRepresentative)
        for peer in peers {
            let model = peer.viewModel
            let countsTwoPeople = model.groups.first { $0.id == groupID }?.members.count == 2
            #expect(countsTwoPeople)
            #expect(model.callStatus(for: groupID) == .inCall)
        }
        for peer in samePerson {
            let listeners = try mediaPeers(peer)
            #expect(listeners == [outsiderID])
        }

        let call = outsideModel.currentCallReference, deadline = outsideModel.callDisconnectDeadline
        let remaining = Set(samePerson.dropLast().map { $0.viewModel.localMemberIdentity.memberID })
        outside.callSession.authenticate(remaining.sorted(), route: .webRTC)
        let surviving = try mediaPeers(outside)
        #expect(surviving == remaining)
        #expect(outsideModel.currentCallReference == call && outsideModel.callDisconnectDeadline == deadline)
    }

    @Test func onlyTheCurrentPersonsDevicesDoNotProvideCallAccessOrMediaAdmission() throws {
        let fixture = try RegularRepresentativeFixture(enforce: true)
        defer { fixture.stop() }
        let model = fixture.harness.viewModel
        let ownDevices = ["second-device", "third-device"]
        fixture.harness.callSession.authenticate(ownDevices, route: .webRTC)
        for id in ownDevices {
            let signer = try fixture.signer(id, account: "a")
            try fixture.deliver(signer)
            let challenge = try #require(model.peerProfiles[id]?.challenge)
            let status = try SharedCallAccess(groupID: fixture.groupID, recipientMemberID: "local",
                challenge: challenge, revision: 1, hasActiveRight: true, activeUntil: nil,
                mediaReady: true, isEstablished: true, lastSponsoredStart: nil).signed(by: signer)
            model.receiveCallAccess(
                peerID: id,
                message: .init(namespace: SharedCallAccess.namespace, payload: try JSONEncoder().encode(status)))
            #expect(model.peerProfiles[id]?.callAccess == nil)
        }
        #expect(model.currentRepresentativeProfiles.isEmpty && model.callAccessAdmittedMemberships.isEmpty)
        #expect(!model.callAccessState.isEstablished && !model.canPrepareCallMedia)
        #expect(!model.isCallMediaStarted)
        #expect(model.callStatus(for: fixture.groupID) == .connecting)
    }

    @Test func additionalDeviceFollowsTheRepresentativesVolumeAndSpeakingRow() async throws {
        let fixture = try RegularRepresentativeFixture()
        defer { fixture.stop() }
        let harness = fixture.harness, model = harness.viewModel
        let phone = try fixture.signer("phone"), tablet = try fixture.signer("tablet")
        harness.callSession.authenticate(["phone", "tablet"])
        try fixture.deliver(phone)
        model.setRemoteOutputVolume(peerID: "phone", volume: 0)
        try fixture.deliver(tablet)
        await AppTestSupport.waitUntil { model.isAudioReady }
        try #require(model.isAudioReady)
        #expect(model.remoteOutputVolume(for: "tablet") == 0)
        #expect(model.currentAudioPipelineConfiguration().peerOutputVolumes["tablet"] == 0)

        let pulse = Array(repeating: Float(0.2), count: 480) + Array(repeating: Float(-0.2), count: 480)
        let frame = PCMFrame(sequenceNumber: 1, format: .intercomPacketAudio, capturedAt: 100, samples: pulse)
        let beforeMuted = harness.outputBackend.scheduledFrames.count
        harness.callSession.receive(
            try AppTestSupport.receivedAudioPacket(peerID: "tablet", frame: frame, codec: .pcm16))
        await AppTestSupport.waitUntil { harness.outputBackend.scheduledFrames.count >= beforeMuted + 8 }
        #expect(harness.outputBackend.scheduledFrames.count >= beforeMuted + 8)
        #expect(harness.outputBackend.scheduledFrames.dropFirst(beforeMuted).flatMap(\.samples).allSatisfy {
            abs($0) < 0.001
        })
        let person = try #require(model.selectedGroup?.members.first { $0.id == "phone" })
        #expect(person.isTalking && person.receivedAudioPacketCount == 1 && person.playedAudioFrameCount == 0)

        model.setRemoteOutputVolume(peerID: "phone", volume: 1)
        let beforeUnmuted = harness.outputBackend.scheduledFrames.count
        let next = PCMFrame(sequenceNumber: 2, format: frame.format, capturedAt: 100.2, samples: pulse)
        harness.callSession.receive(
            try AppTestSupport.receivedAudioPacket(peerID: "tablet", frame: next, codec: .pcm16))
        let heardTablet: @MainActor () -> Bool = {
            harness.outputBackend.scheduledFrames.dropFirst(beforeUnmuted).flatMap(\.samples).contains {
                abs($0) > 0.1
            }
        }
        await AppTestSupport.waitUntil(heardTablet)
        #expect(heardTablet())
        #expect(model.selectedGroup?.members.first { $0.id == "phone" }?.playedAudioFrameCount == 1)
        try verifySpeakingRow(harness, afterTabletAudio: frame)
    }

    private func verifySpeakingRow(_ harness: AppTestSupport.Harness, afterTabletAudio frame: PCMFrame) throws {
        let model = harness.viewModel
        model.setRemotePeerMuteState(peerID: "phone", isMuted: true)
        let person = try #require(model.selectedGroup?.members.first { $0.id == "phone" })
        #expect(person.isMuted && person.isTalking && person.voiceLevel > 0)
        #expect(!model.isRemoteVoiceMeterSilenced(for: person))
        model.setRemotePeerMuteState(peerID: "phone", isMuted: false)
        harness.callSession.receive(
            try AppTestSupport.receivedAudioPacket(peerID: "phone", frame: frame, codec: .pcm16))
        harness.callSession.authenticate(["phone"])
        #expect(model.selectedGroup?.members.first { $0.id == "phone" }?.isTalking == true)
        model.expireRemoteTalkers(now: Date().timeIntervalSince1970 + 2)
        model.setRemotePeerMuteState(peerID: "phone", isMuted: true)
        let quiet = try #require(model.selectedGroup?.members.first { $0.id == "phone" })
        #expect(!quiet.isTalking && model.isRemoteVoiceMeterSilenced(for: quiet))
    }

    @Test func freshRepresentativeProofRetainsThePersonsAudioSettings() throws {
        let fixture = try RegularRepresentativeFixture()
        defer { fixture.stop() }
        let harness = fixture.harness, model = harness.viewModel
        let phone = try fixture.signer("phone"), tablet = try fixture.signer("tablet")
        harness.callSession.authenticate(["phone", "tablet"])
        try fixture.deliver(phone)
        model.setRemoteOutputVolume(peerID: "phone", volume: 0)
        model.setRemoteSoundIsolationEnabled(peerID: "phone", enabled: true)
        let oldProfile = try fixture.profile(tablet)
        try fixture.deliver(oldProfile)
        #expect(model.currentAudioPipelineConfiguration().peerSoundIsolationEnabled["tablet"] == true)
        harness.callSession.authenticate(["phone"])
        harness.callSession.authenticate(["phone", "tablet"])
        try fixture.deliver(tablet)
        #expect(model.currentAudioPipelineConfiguration().peerOutputVolumes["tablet"] == 0)
        let previousMembership = try fixture.profile(tablet)
        harness.callSession.authenticate(["tablet"])
        try fixture.deliver(previousMembership)
        #expect(model.callAccessAdmittedMemberships.isEmpty)
        try fixture.deliver(tablet)
        #expect(model.currentRepresentativeProfiles.keys.sorted() == ["tablet"])
        #expect(model.remoteOutputVolume(for: "tablet") == 0)
        #expect(model.isRemoteSoundIsolationEnabled(peerID: "tablet"))
        #expect(model.currentAudioPipelineConfiguration().peerOutputVolumes["tablet"] == 0)
    }

    private func mediaPeers(_ endpoint: AppTestSupport.Harness) throws -> Set<String> {
        let policy = try #require(endpoint.callSession.audioPolicies.last?.peerPolicy)
        guard case let .admittedMemberships(memberships) = policy else {
            Issue.record("The app must install explicit media admission")
            return []
        }
        #expect(memberships == endpoint.viewModel.callAccessAdmittedMemberships)
        return Set(memberships.keys.map(\.rawValue))
    }

    private func makeSharedGroup(
        ownedBy author: AppTestSupport.Harness, others: [AppTestSupport.Harness]
    ) throws -> UUID {
        let model = author.viewModel
        try #require(model.createTalkGroup(name: "Shared group", connectIfIdle: false))
        let groupID = try #require(model.selectedGroup?.id)
        let invitation = try #require(model.makeGroupInviteURL(for: groupID))
        for peer in others { try peer.viewModel.acceptInviteURL(invitation, connectIfIdle: false) }
        return groupID
    }

    private func connectAndVerifyGroup(
        _ fixture: AccountCallFixture, peers: [AppTestSupport.Harness], groupID: UUID
    ) throws {
        for peer in peers {
            let model = peer.viewModel
            let localID = model.localMemberIdentity.memberID
            let others = peers.filter { $0.viewModel.localMemberIdentity.memberID != localID }
            let started = model.startCall(to: .group(groupID), accountAccessID: model.accountAccessID)
            try #require(started)
            peer.callSession.authenticate(others.map { $0.viewModel.localMemberIdentity.memberID }, route: .webRTC)
            for source in others { try fixture.deliverProfile(from: source, to: peer) }
        }
    }
}
