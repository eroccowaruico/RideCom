import AudioMixer
import Foundation
import RTC
import Testing
import VADGate
#if os(iOS)
import SwiftUI
#endif
@testable import RideIntercom

extension AppTests {
@MainActor
struct DiagnosticsPresentationTests {
    @Test func networkFailureFollowsTheCallAndClearsOnTransportDisconnect() {
        let model = AppTestSupport.makeHarness().viewModel
        defer { model.disconnect() }
        let first = model.groups[0], second = model.groups[1]
        let network = DiagnosticsNetworkView(viewModel: model)
        model.selectGroup(first)
        model.handleTransportEvent(.serviceError("Audio publishing failed"))
        #expect(network.summaryText == "Network diagnostics")
        #expect(network.connectionFailure?.diagnosticDetail == "Audio publishing failed")

        model.selectGroup(second, connectIfIdle: false)
        #expect(model.activeGroupID == first.id)
        #expect(network.summaryText.contains("Connect to a group"))
        #expect(network.connectionFailure == nil)
        #expect(model.internetFailureDetail == "Audio publishing failed")

        model.selectGroup(first, connectIfIdle: false)
        #expect(network.summaryText == "Network diagnostics")
        #expect(network.connectionFailure?.diagnosticDetail == "Audio publishing failed")
        model.handleTransportEvent(.disconnected)
        #expect(model.internetFailureDetail == nil)
        #expect(network.summaryText.contains("Connect to a group"))
    }

    @Test func transmitProjectionPreservesFailureMuteAndFallbackWithoutReadingLiveState() {
        let harness = AppTestSupport.makeHarness()
        var input = DiagnosticsInput(harness.viewModel)
        input.audioErrorMessage = "failed"
        input.isMuted = true
        input.isAudioReady = true
        input.preferredTransmitCodec = .opus
        input.selectedTransmitCodec = .pcm16
        let presentation = TransmitPipelinePresentation(input: input)
        harness.viewModel.audioErrorMessage = nil
        harness.viewModel.isMuted = false
        #expect(presentation.sessionStep.state == .blocked)
        #expect(presentation.inputStreamStep.state == .muted)
        #expect(presentation.codecStep.state == .waiting)
        #expect(presentation.codecStep.detail.contains("Fallback"))
        #expect(presentation.rtcStep.accessibilityIdentifier == "pipeline-rtc-step")
    }

    @Test func isolationSettingsAreVisibleBeforeAudioAndRemainSeparateFromAppliedState() {
        let model = AppTestSupport.makeHarness().viewModel
        model.isSoundIsolationEnabled = true
        model.receiveMixSoundIsolationEnabled = false
        var input = DiagnosticsInput(model)
        let initialTransmit = TransmitPipelinePresentation(input: input).isolationStep.detail
        #expect(initialTransmit == "On · Not measured")
        let initialReceive = ReceivePipelinePresentation(input: input).outputBusStep.detail
        #expect(initialReceive.hasSuffix("Voice Isolation Off · Not measured"))

        input.isAudioReady = true
        input.isMuted = false
        let bypassed = MixerEffectSnapshot(
            id: "sound-isolation", typeName: "SoundIsolation", index: 0, state: .bypassed, parameters: [])
        input.transmitIsolationEffectChainSnapshot = .init(id: AppAudioTransmitter.isolationBusID, effects: [bypassed])
        input.receiveOutputEffectChainSnapshot = .init(id: "rx-master", effects: [bypassed])
        let bypassedTransmit = TransmitPipelinePresentation(input: input).isolationStep
        #expect(bypassedTransmit.detail == "On · bypassed")
        #expect(bypassedTransmit.state == .passing)
        let bypassedReceive = ReceivePipelinePresentation(input: input).outputBusStep
        #expect(bypassedReceive.detail.hasSuffix("Voice Isolation Off · bypassed"))
    }

    @Test func receiveIsolationUsesEachPeersCurrentRouteAndSetting() {
        let model = AppTestSupport.makeHarness().viewModel
        model.remoteSoundIsolationEnabled = ["first": true]
        var input = DiagnosticsInput(model)
        input.isAudioReady = true
        let unavailable = MixerEffectSnapshot(
            id: "sound-isolation", typeName: "SoundIsolation", index: 0, state: .unavailable, parameters: [])
        input.audioMixerSnapshot.buses = [
            .init(id: "rx-peer-first", volume: 1, sourceCount: 0, effectCount: 1, effectChain: [unavailable])
        ]
        let withoutRoute = ReceivePipelinePresentation(input: input)
        #expect(withoutRoute.peerIsolationDetail(for: "first") == "Voice Isolation On · Not measured")

        input.audioMixerSnapshot.routes = [.init(sourceBusID: "rx-peer-first", destinationBusID: "rx-master")]
        let receive = ReceivePipelinePresentation(input: input)
        model.remoteSoundIsolationEnabled = [:]
        #expect(receive.peerIsolationDetail(for: "first") == "Voice Isolation On · unavailable")
        #expect(receive.peerIsolationDetail(for: "second") == "Voice Isolation Off · Not measured")
    }

    @Test func transmitBranchesDistinguishOffersLocalCoverageAndStaleReports() throws {
        let model = AppTestSupport.makeHarness().viewModel
        let now = Date().timeIntervalSince1970
        let groups = IntercomSeedData.recentGroups
        model.activeGroupID = groups[0].id
        model.selectedGroup = groups[1]
        model.isAudioReady = true
        model.networkDiagnostics = .init(generatedAt: now,
            routes: [.init(route: .webRTC, statistics: .init(bufferedBytes: 1228))],
            outboundAudioDispatch: .init(offeredRoutes: [.multipeer], internetCoveredByLocal: true, observedAt: now - 2,
                transportAcceptance: [.multipeer: true]))
        let otherGroup = TransmitPipelinePresentation(input: DiagnosticsInput(model)).outboundRoutes(now: now)
        #expect(otherGroup.branches.map(\.state) == [.idle, .idle])
        #expect(otherGroup.branches.first?.detail == "No audio dispatch observed")

        model.selectedGroup = groups[0]
        let local = TransmitPipelinePresentation(input: DiagnosticsInput(model)).outboundRoutes(now: now)
        #expect(local.summary == "Last audio dispatch · 2s ago")
        #expect(local.branches.map(\.state) == [.passing, .idle])
        #expect(local.branches.first?.detail == "Accepted by transport")
        #expect(local.branches.last?.detail == "Covered by Local / Send queue: 1228 B")

        model.networkDiagnostics?.outboundAudioDispatch?.offeredRoutes = [.multipeer, .webRTC]
        model.networkDiagnostics?.outboundAudioDispatch?.internetCoveredByLocal = false
        model.networkDiagnostics?.outboundAudioDispatch?.transportAcceptance = nil
        let older = TransmitPipelinePresentation(input: DiagnosticsInput(model)).outboundRoutes(now: now)
        #expect(older.branches.map(\.state) == [.waiting, .waiting])
        #expect(older.branches.first?.detail == "Acceptance not measured")

        model.networkDiagnostics?.outboundAudioDispatch?.transportAcceptance = [.multipeer: true, .webRTC: false]
        let mixed = TransmitPipelinePresentation(input: DiagnosticsInput(model))
        let branches = mixed.outboundRoutes(now: now).branches
        #expect(branches.map(\.state) == [.passing, .waiting])
        #expect(branches.last?.detail == "Not accepted by transport / Send queue: 1228 B")
        let stale = mixed.outboundRoutes(now: now + 16)
        #expect(stale.branches.map(\.state) == [.idle, .idle])
        #expect(stale.branches.last?.detail == "Last dispatch is stale / Send queue: Not measured")

        #if os(iOS)
        for (name, size) in [("standard", DynamicTypeSize.large), ("accessibility", .accessibility5)] {
            let view = LiveTransmitPipelineView(viewModel: model, expandedStage: .constant("rtc"))
                .frame(width: 370)
                .padding()
                .background(AppColorPalette.listScreenBackground)
                .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let data = try #require(renderer.uiImage?.pngData())
            Attachment.record(data, named: "tx-dispatch-\(name).png")
        }
        #endif
    }

    @Test func transmitProjectionDisplaysAnalyzerInputOnlyWhenActive() throws {
        let harness = AppTestSupport.makeHarness()
        let gate = VADGate(configuration: .init())
        let analysis = gate.process(samples: Array(repeating: 0.001, count: 480), duration: 0.010)
        harness.viewModel.vadGateRuntimeSnapshot = gate.runtimeSnapshot
        var input = DiagnosticsInput(harness.viewModel)
        #expect(TransmitPipelinePresentation(input: input).voiceActivityAnalysis == nil)

        input.isAudioReady = true
        let measured = try #require(TransmitPipelinePresentation(input: input).voiceActivityAnalysis)
        #expect(measured == analysis)
        #expect(abs(measured.rmsDBFS + 60) < 0.01)

        input.isMuted = true
        #expect(TransmitPipelinePresentation(input: input).voiceActivityAnalysis == nil)
    }

    @Test func receiveProjectionPreservesUnknownCodecAndFallbackPeerDetails() {
        let harness = AppTestSupport.makeHarness(groups: [])
        var input = DiagnosticsInput(harness.viewModel)
        input.authenticatedPeerIDs = ["new-peer"]
        input.connectedPeerIDs = []
        let presentation = ReceivePipelinePresentation(input: input)
        #expect(presentation.receiveParticipants.map(\.id) == ["new-peer"])
        #expect(presentation.receiveParticipants.first?.activeCodec == nil)
        #expect(presentation.receivePeerStates.isEmpty)
        #expect(presentation.outputStep.accessibilityIdentifier == "receive-pipeline-output-step")
        #expect(presentation.outputEffectStages.isEmpty)
        input.isOutputMuted = true
        #expect(ReceivePipelinePresentation(input: input).outputStep.state == .muted)
        input.isOutputMuted = false
        input.outputVolume = 0
        #expect(ReceivePipelinePresentation(input: input).outputStep.state == .waiting)
    }

    @Test func receivePeerRoutesReportTheLastObservationForEachPeer() {
        var input = DiagnosticsInput(AppTestSupport.makeHarness().viewModel, now: 100)
        let first = PeerID(rawValue: "first")
        let second = PeerID(rawValue: "second")
        let third = PeerID(rawValue: "third")
        let relay = PeerID(rawValue: "relay")
        let local = PeerID(rawValue: "local")
        input.networkDiagnostics = .init(peers: [
            .init(peerID: first, route: .multipeer, path: [first, relay, local], observedAt: 97),
            .init(peerID: second, route: .webRTC, path: [second, local], observedAt: 84),
            .init(peerID: third, route: .multipeer, path: [third, local], observedAt: 101)
        ])
        let presentation = ReceivePipelinePresentation(input: input)
        #expect(presentation.peerPathDetail(for: first.rawValue) == "Last path: Local relayed · 3s ago")
        #expect(presentation.peerDetail(for: second.rawValue).paths == "Last path: Internet · 16s ago · Stale")
        #expect(presentation.peerPathDetail(for: third.rawValue) == "Last path: Local direct · 0s ago")
        #expect(presentation.peerPathDetail(for: "unobserved") == "Path not measured")
    }
}
}

extension AppTests.DiagnosticsPresentationTests {
    #if os(iOS)
    @Test func renderNetworkAtStandardAndLargestTextSizes() throws {
        let model = AppTestSupport.makeHarness().viewModel
        let origin = PeerID(rawValue: "11111111-origin")
        let firstRelay = PeerID(rawValue: "22222222-relay")
        let secondRelay = PeerID(rawValue: "33333333-relay")
        let receiver = PeerID(rawValue: "44444444-receiver")
        let direct = PeerID(rawValue: "55555555-direct")
        let group = try IntercomGroup(name: "Paths Ride", members: [
            .init(id: origin.rawValue, displayName: "Haruka from the Ridge Team"),
            .init(id: direct.rawValue, displayName: "Kenta"),
            .init(id: receiver.rawValue, displayName: "Me")
        ])
        model.selectedGroup = group
        model.activeGroupID = group.id
        let now = Date().timeIntervalSince1970
        model.callNetworkObservations.peerAuthentication[origin.rawValue] = .init(
            state: .authenticatedAgain, observedAt: Date(timeIntervalSince1970: now - 3))
        model.peerAudioReceipts[origin.rawValue] = .init(receivedAt: now, route: .webRTC, routeChange: .init(
            previousRoute: .multipeer, currentRoute: .webRTC, observedAt: now - 2))
        var internet = RTCNetworkStatistics(roundTripTime: 0.042, bufferedBytes: 12_345)
        internet.packetLoss = 0.004
        var drops = RTCEventDropReport()
        drops.overflow = 7
        drops.expired = 12
        model.lastRouteMetrics = .init(route: .webRTC, jitter: 0.006)
        model.handleTransportEvent(.routesChanged(.init(activeRoute: .multipeer, mediaRoute: .multipeer,
            availableRoutes: [.multipeer, .webRTC], isHandoverInProgress: false)))
        model.handleTransportEvent(.routesChanged(.init(activeRoute: .multipeer, mediaRoute: .multipeer,
            availableRoutes: [.multipeer], isHandoverInProgress: false)))
        model.handleTransportEvent(.serviceError("Audio publishing · HTTP 502"))
        model.networkDiagnostics = .init(generatedAt: now - 20,
                routes: [.init(route: .webRTC, statistics: internet, eventDrops: ["transport": drops])],
                                        peers: [
                    .init(
                        peerID: origin, route: .multipeer, path: [origin, firstRelay, secondRelay, receiver],
                        observedAt: now - 2),
            .init(peerID: direct, route: .webRTC, path: [direct, receiver], observedAt: now - 20)
        ])

        try attachNetworkSnapshots(model)
    }

    private func attachNetworkSnapshots(_ model: IntercomViewModel) throws {
        for (name, size) in [("standard", DynamicTypeSize.large), ("accessibility", .accessibility5)] {
            let view = DiagnosticsNetworkView(viewModel: model)
                .padding(12)
                .frame(width: 320)
                .background(AppColorPalette.listScreenBackground)
                .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: view)
            let frame = try #require(renderer.uiImage?.cgImage)
            let cards = try #require(frame.cropping(to: CGRect(
                x: 0, y: 0, width: frame.width, height: min(frame.height, 3300)
            )))
            Attachment.record(try #require(UIImage(cgImage: cards).pngData()), named: "network-metrics-\(name).png")
            let height = min(frame.height, 3800)
            let focused = try #require(frame.cropping(to: CGRect(
                x: 0, y: frame.height - height, width: frame.width, height: height
            )))
            let data = try #require(UIImage(cgImage: focused).pngData())
            Attachment.record(data, named: "network-paths-\(name).png")
        }
    }

    @Test func networkQueueRowFitsAtTheLargestTextSize() throws {
        let title = "Send queue"
        let value = "12345 B"
        let row = DiagnosticsValueRow(title, value: value)
            .frame(width: 260)
            .environment(\.dynamicTypeSize, .accessibility5)
        let stacked = VStack(alignment: .leading, spacing: AppSpacing.extraSmall) {
            Text(verbatim: title)
            Text(verbatim: value).monospacedDigit()
        }
        .font(.subheadline)
        .frame(width: 260)
        .environment(\.dynamicTypeSize, .accessibility5)

        let actualHeight = try #require(ImageRenderer(content: row).uiImage?.size.height)
        let stackedHeight = try #require(ImageRenderer(content: stacked).uiImage?.size.height)
        #expect(actualHeight <= stackedHeight + 1)
    }
    #endif

    @Test func effectChainsGiveSendAndReceiveTheSamePriority() {
        let model = AppTestSupport.makeHarness().viewModel
        var input = DiagnosticsInput(model)
        let bypassed = MixerEffectSnapshot(id: "first", typeName: "Fixture", index: 0, state: .bypassed)
        let active = MixerEffectSnapshot(id: "second", typeName: "Fixture", index: 1, state: .active)
        let unavailable = MixerEffectSnapshot(id: "third", typeName: "Fixture", index: 2, state: .unavailable)
        let waiting = MixerEffectSnapshot(id: "later", typeName: "Fixture", index: 3, state: .active,
                                          parameters: [.init(id: "runtimeState", value: "silence")])
        struct Example {
            let effects: [MixerEffectSnapshot]
            let state: PipelineStepState
            let detail: String
        }
        let examples = [
            Example(effects: [], state: .idle, detail: "No effects"),
            Example(effects: [bypassed], state: .idle, detail: "1 stages / first bypassed"),
            Example(effects: [bypassed, active], state: .passing, detail: "2 stages / second active"),
            Example(effects: [bypassed, active, unavailable, waiting], state: .waiting,
                    detail: "4 stages / third unavailable")
        ]
        for example in examples {
            input.transmitEffectChainSnapshot = .init(id: "tx", effects: example.effects)
            input.receiveOutputEffectChainSnapshot = .init(id: "rx", effects: example.effects)
            input.isAudioReady = true
            let transmit = TransmitPipelinePresentation(input: input)
            let receive = ReceivePipelinePresentation(input: input)
            #expect(transmit.mixerEffectChainStep.state == example.state)
            #expect(receive.outputEffectChainStep.state == example.state)
            #expect(transmit.mixerEffectChainStep.detail == example.detail)
            #expect(receive.outputEffectChainStep.detail == example.detail)
            #expect(transmit.transmitEffectStages.map(\.id) == example.effects.map(\.id))
            #expect(receive.outputEffectStages == transmit.transmitEffectStages)
        }
        input.isAudioReady = false
        let unavailableSteps = [
            TransmitPipelinePresentation(input: input).mixerEffectChainStep,
            ReceivePipelinePresentation(input: input).outputEffectChainStep
        ]
        #expect(unavailableSteps.allSatisfy { $0.state == .idle && $0.detail == "Not available" })
    }

    @Test func transmitProjectionDoesNotReportEncodedAudioAsNetworkDelivery() {
        let harness = AppTestSupport.makeHarness()
        harness.viewModel.isAudioReady = true
        harness.viewModel.sentVoicePacketCount = 10
        var input = DiagnosticsInput(harness.viewModel)
        input.isVoiceActive = true
        input.selectedGroupConnectionState = .localConnected
        let presentation = TransmitPipelinePresentation(input: input)

        #expect(presentation.rtcStep.detail.contains("Control Connected"))
        #expect(!presentation.rtcStep.detail.contains("10"))
        #expect(presentation.encodedAudioPacketCount == 10)
        #expect(presentation.codecStep.state == .waiting)
        #expect(presentation.codecStep.detail.contains("Encode not measured"))
        input.encodedAudioPacketCount = 0
        #expect(TransmitPipelinePresentation(input: input).codecStep.state == .waiting)
        input.isAudioReady = false
        let paused = TransmitPipelinePresentation(input: input)
        #expect(paused.encodedAudioPacketCount == nil)
        #expect(paused.rtcStep.detail.contains("Control Connected / Media Idle"))
        #expect(paused.rtcStep.state == .idle)
    }

    @Test func connectedTransmitTracksAcceptanceSilenceAndResumeSeparatelyFromControl() {
        let model = AppTestSupport.makeHarness().viewModel
        let group = IntercomSeedData.recentGroups[0]
        model.activeGroupID = group.id
        model.selectedGroup = group
        model.isAudioReady = true
        func step(now: TimeInterval) -> PipelineStep {
            var input = DiagnosticsInput(model, now: now)
            input.selectedGroupConnectionState = .localConnected
            return TransmitPipelinePresentation(input: input).rtcStep
        }

        #expect(step(now: 10).state == .waiting)
        #expect(step(now: 10).detail.contains("Audio TX not measured"))
        model.networkDiagnostics = .init(generatedAt: 10, outboundAudioDispatch: .init(
            offeredRoutes: [.multipeer], internetCoveredByLocal: true, observedAt: 10,
            transportAcceptance: [.multipeer: true]))
        #expect(step(now: 9.99).detail.contains("Last dispatch · 0s ago"))
        #expect(step(now: 12).state == .passing)
        #expect(step(now: 12).detail.contains("Last dispatch · 2s ago"))
        #expect(step(now: 12.01).state == .waiting)
        #expect(step(now: 13).state == .waiting)
        #expect(step(now: 13).detail.contains("Control Connected"))
        #expect(step(now: 13).detail.contains("Audio TX idle"))
        model.networkDiagnostics?.outboundAudioDispatch?.observedAt = 14
        model.networkDiagnostics?.outboundAudioDispatch?.transportAcceptance = [.multipeer: false]
        #expect(step(now: 14).state == .waiting)
        #expect(step(now: 14).detail.contains("Audio not accepted by transport"))
        model.networkDiagnostics?.outboundAudioDispatch?.transportAcceptance = nil
        #expect(step(now: 14).detail.contains("Audio acceptance not measured"))

        let subsequent = RTCOutboundAudioDispatch(offeredRoutes: [.webRTC], internetCoveredByLocal: false,
            observedAt: 15, transportAcceptance: [.webRTC: true])
        var fresh = DiagnosticsInput(model, now: 15, localDispatch: subsequent)
        fresh.selectedGroupConnectionState = .internetConnected
        let resumed = TransmitPipelinePresentation(input: fresh)
        #expect(resumed.rtcStep.state == .passing)
        #expect(resumed.outboundRoutes(now: 15).branches.last?.detail.contains("Accepted by transport") == true)
        model.selectedGroup = IntercomSeedData.recentGroups[1]
        #expect(DiagnosticsInput(model, now: 15, localDispatch: subsequent).outboundAudioDispatch == nil)
    }
}
