import AudioCore
import Foundation
import RTC
import SoundIsolation
import Testing
#if os(iOS)
import SwiftUI
#endif
@testable import RideIntercom

extension AppTests {
    @MainActor
    struct ReceiveAudioReceiptDiagnosticsTests {
        @Test func receiveParticipantConnectionUsesTheLiveMembershipOfTheSelectedCall() throws {
            let group = try receiptGroup()
            let model = AppTestSupport.makeHarness(groups: [group]).viewModel
            model.selectedGroup = group
            model.activeGroupID = group.id
            model.connectedPeerIDs = ["first", "second"]
            model.authenticatedPeerIDs = ["first"]
            func members() -> [GroupMember] {
                ReceivePipelinePresentation(input: DiagnosticsInput(model)).receiveParticipants
            }
            #expect(members().map(\.connectionState) == [.connected, .connected])
            #expect(members().map(\.authenticationState) == [.authenticated, .pending])

            model.connectedPeerIDs = []
            model.authenticatedPeerIDs = []
            #expect(members().map(\.connectionState) == [.offline, .offline])

            model.activeGroupID = UUID()
            model.authenticatedPeerIDs = ["other-call-peer"]
            #expect(members().map(\.id) == ["first", "second"])
            #expect(members().map(\.connectionState) == [.offline, .offline])
        }

        @Test func receiveActivityFollowsThePeerEvenWhenSilentOrDecodeFails() async throws {
            let group = try receiptGroup()
            let harness = AppTestSupport.makeHarness(groups: [group])
            let model = harness.viewModel
            model.selectGroup(group)
            harness.callSession.authenticate(["first", "second"])
            defer { model.disconnect() }
            await AppTestSupport.waitUntil { model.isAudioReady }
            try #require(model.isAudioReady)
            func presentation() -> ReceivePipelinePresentation { .init(input: DiagnosticsInput(model)) }

            let snapshot = presentation()
            let first = try #require(snapshot.receiveParticipants.first { $0.id == "first" })
            let second = try #require(snapshot.receiveParticipants.first { $0.id == "second" })
            #expect(snapshot.peerRTCReceiveStep(for: first, paths: "Local direct").state == .waiting)
            let silent = PCMFrame(sequenceNumber: 0, format: .intercomMixer,
                                  samples: Array(repeating: 0, count: 480))
            harness.callSession.receive(
                try AppTestSupport.receivedAudioPacket(peerID: first.id, frame: silent, codec: .pcm16))
            #expect(model.remoteVoiceReceivedAt[first.id] == nil)
            let silence = presentation()
            #expect(silence.peerRTCReceiveStep(for: first, paths: "Local direct").detail.contains("Audio received"))
            #expect(silence.peerRTCReceiveStep(for: first, paths: "Local direct").state == .passing)
            #expect(silence.peerRTCReceiveStep(for: second, paths: "Path not measured").detail
                .contains("Audio RX not measured"))

            try await Task.sleep(for: .milliseconds(2_100))
            var invalid = try AppTestSupport.receivedAudioPacket(peerID: second.id, frame: silent, codec: .pcm16)
            invalid.packet.payload = Data([0xff])
            harness.callSession.receive(invalid)
            let failure = presentation()
            let stale = failure.peerRTCReceiveStep(for: first, paths: "Local direct")
            #expect(stale.state == .waiting)
            #expect(stale.detail.contains("Audio RX idle / Last receipt"))
            #expect(stale.detail.contains(first.connectionState.rawValue))
            #expect(failure.peerRTCReceiveStep(for: second, paths: "Internet").state == .passing)
            #expect(failure.peerDecodeStep(for: second.id).state == .blocked)
            #if os(iOS)
            try attachPeerReceipt(failure, peerID: second.id)
            #endif
            harness.callSession.receive(
                try AppTestSupport.receivedAudioPacket(peerID: first.id, frame: silent, codec: .pcm16))
            #expect(presentation().peerRTCReceiveStep(for: first, paths: "Local direct").state == .passing)
            harness.callSession.authenticate(["second"])
            harness.callSession.authenticate(["first", "second"])
            #expect(presentation().peerRTCReceiveStep(for: first, paths: "Local direct").detail
                .contains("Audio RX not measured"))
            #expect(presentation().input.rtcReceiptTimes.byPeer[second.id] != nil)
            model.disconnect()
            #expect(presentation().peerRTCReceiveStep(for: second, paths: "Internet").state == .idle)
        }

        @Test func peerReceiptRemainsWithAuthenticatedParticipants() async throws {
            let group = try receiptGroup()
            let harness = AppTestSupport.makeHarness(groups: [group])
            let model = harness.viewModel
            defer { model.disconnect() }
            model.selectGroup(group)
            harness.callSession.authenticate(["first", "second"])
            await AppTestSupport.waitUntil { model.isAudioReady }
            try #require(model.isAudioReady)

            let frame = PCMFrame(sequenceNumber: 0, format: .intercomMixer,
                                 samples: Array(repeating: 0, count: 480))
            let first = try AppTestSupport.receivedAudioPacket(peerID: "first", frame: frame, codec: .pcm16)
            var second = try AppTestSupport.receivedAudioPacket(peerID: "second", frame: frame, codec: .pcm16)
            second.packet.payload = Data([0xff])
            func receiptTimes() -> (latest: TimeInterval?, byPeer: [String: TimeInterval]) {
                DiagnosticsInput(model).rtcReceiptTimes
            }
            harness.callSession.receive(first)
            harness.callSession.receive(second)
            let keeper = try #require(receiptTimes().byPeer["first"])
            try #require(receiptTimes().byPeer["second"] != nil)

            model.handleTransportEvent(.connected(peerIDs: ["first"]))
            #expect(receiptTimes().byPeer == ["first": keeper])
            harness.callSession.authenticate(["first", "second"])
            #expect(receiptTimes().byPeer == ["first": keeper])
            harness.callSession.receive(second)
            let latest = try #require(receiptTimes().byPeer["second"])
            try #require(model.removeMember("second", from: group.id))
            #expect(receiptTimes().byPeer == ["first": keeper])
            #expect(receiptTimes().latest == latest)

            model.handleTransportEvent(.linkFailed(willRetry: true))
            #expect(receiptTimes().byPeer.isEmpty)
            #expect(receiptTimes().latest == latest)
            model.disconnect()
            #expect(receiptTimes().latest == nil)
        }

        @Test func receiveIsolationChangesOnlyTheSelectedAuthenticatedPeer() async throws {
            let group = try receiptGroup()
            let harness = AppTestSupport.makeHarness(groups: [group])
            let model = harness.viewModel
            defer { model.disconnect() }
            model.selectGroup(group)
            harness.callSession.authenticate(["first", "second"])
            await AppTestSupport.waitUntil { model.isCallMediaStarted }
            try #require(model.isCallMediaStarted)
            let call = model.currentCallReference
            let peers = ["first", "second"]
            let bypassed = "Voice Isolation Off · bypassed"
            let active = "Voice Isolation On · active"

            for (index, enabled) in [false, true, false].enumerated() {
                model.setRemoteSoundIsolationEnabled(peerID: "first", enabled: enabled)
                let frame = PCMFrame(sequenceNumber: UInt64(index), format: .intercomMixer,
                                     capturedAt: 1000 + Double(index) * 0.01,
                                     samples: Array(repeating: 0.15, count: 480))
                for peer in peers {
                    harness.callSession.receive(
                        try AppTestSupport.receivedAudioPacket(peerID: peer, frame: frame, codec: .pcm16))
                }
                model.refreshPackageRuntimeSnapshots()
                let input = DiagnosticsInput(model)
                let presentation = ReceivePipelinePresentation(input: input)
                let states = model.audioPipeline.isolationRuntimeSnapshots
                #expect(states["rx-peer-first"]?.state == (enabled ? .active : .bypassed))
                #expect(states["rx-peer-second"]?.state == .bypassed)
                #expect(states["rx-master"]?.state == .bypassed)
                #expect(presentation.peerIsolationDetail(for: "first") == (enabled ? active : bypassed))
                #expect(presentation.peerIsolationDetail(for: "second") == bypassed)
                #expect(presentation.outputBusStep.detail.contains(bypassed))
                for peer in peers {
                    #expect(input.receiveDecodeDiagnostics.peerCounts[peer]?.pcmPackets == index + 1)
                    #expect(presentation.peerPlayoutStep(for: peer).state == .passing)
                }
                #expect(model.currentCallReference == call)
                #expect(model.authenticatedPeerIDs.sorted() == peers)
            }
        }

        private func receiptGroup() throws -> IntercomGroup {
            try IntercomGroup(name: "RX receipt", members: [
                .init(id: "member-local", displayName: "You"),
                .init(id: "first", displayName: "Haruka"),
                .init(id: "second", displayName: "Kenta")
            ], accessSecret: "fixture-rx-receipt")
        }

        #if os(iOS)
        private func attachPeerReceipt(_ presentation: ReceivePipelinePresentation, peerID: String) throws {
            for (name, size) in [("standard", DynamicTypeSize.large), ("accessibility", .accessibility5)] {
                let view = DiagnosticsReceiveDetails(presentation: presentation, expandedStage: .constant(peerID))
                    .dynamicTypeSize(size).frame(width: 370).padding().background(AppColorPalette.listScreenBackground)
                Attachment.record(try #require(ImageRenderer(content: view).uiImage?.pngData()),
                                  named: "rx-peer-receipt-\(name).png")
            }
        }
        #endif
    }
}
