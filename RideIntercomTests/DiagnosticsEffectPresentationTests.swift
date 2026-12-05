import AVFAudio
import Foundation
import AudioCore
import AudioMixer
import Codec
import RTC
import SessionManager
import Testing
import VADGate
import SoundIsolation
import PeakLimiter
import SwiftUI
@testable import RideIntercom

extension AppTests.DiagnosticsTests {
    @Test func effectChainDisplayPreservesRuntimeRegisteredOrder() {
        let runtimeChain = AudioEffectChainSnapshot(
            id: "custom",
            effects: [
                effect(
                    id: "noise-reducer",
                    typeName: "NoiseReducer",
                    index: 0,
                    state: .active,
                    labelAndDetail: ("NR", "Ready")
                ),
                effect(
                    id: "sound-isolation",
                    typeName: "SoundIsolation",
                    index: 1,
                    state: .active,
                    labelAndDetail: ("SI", "Enabled")
                ),
                effect(
                    id: "custom-tail",
                    typeName: "CustomEffect",
                    index: 2,
                    state: .bypassed,
                    labelAndDetail: ("Tail", "Bypassed")
                )
            ]
        )

        let displayStages = runtimeChain.stages.map(EffectChainStage.init(snapshot:))

        #expect(displayStages.map(\.id) == ["noise-reducer", "sound-isolation", "custom-tail"])
        #expect(runtimeChain.compactSummary == "NR, SI, Tail")
        #expect(displayStages.map(\.state) == [.passing, .passing, .idle])
    }

    private func effect(
        id: String,
        typeName: String,
        index: Int,
        state: MixerEffectState,
        labelAndDetail: (shortLabel: String, detail: String)
    ) -> MixerEffectSnapshot {
        MixerEffectSnapshot(
            id: id,
            typeName: typeName,
            index: index,
            state: state,
            parameters: [
                MixerEffectParameterSnapshot(id: "package", value: typeName),
                MixerEffectParameterSnapshot(id: "name", value: labelAndDetail.shortLabel),
                MixerEffectParameterSnapshot(id: "shortLabel", value: labelAndDetail.shortLabel),
                MixerEffectParameterSnapshot(id: "detail", value: labelAndDetail.detail),
                MixerEffectParameterSnapshot(id: "runtimeState", value: state.rawValue)
            ]
        )
    }

    @Test func effectStagesKeepTheImplementationStateWordThatTheDotMerges() {
        func stage(_ state: AudioEffectStageRuntimeState) -> EffectChainStage {
                EffectChainStage(
                    snapshot: AudioEffectStageSnapshot(
                        id: "isolation", package: "AudioMixer", name: "SoundIsolation",
                                                                shortLabel: "ISO", detail: "", state: state))
        }
        // The dot merges waiting with unavailable and bypassed with idle; the word keeps them apart.
        #expect(stage(.waiting).state == stage(.unavailable).state)
        #expect(stage(.bypassed).state == stage(.idle).state)
            #expect(
                [AudioEffectStageRuntimeState.active, .waiting, .unavailable, .bypassed, .idle].map {
                    stage($0).runtimeState
                }
                == ["active", "waiting", "unavailable", "bypassed", "idle"])
    }

    @Test func voiceIndicatorStepsIgnoreNoiseAndRoundSpeechToQuarters() {
        #expect(StandardVoiceIndicator.step(for: 0) == 0)
        #expect(StandardVoiceIndicator.step(for: 0.0005) == 0, "Below the quietest speech is silence")
        let quiet = StandardVoiceIndicator.step(for: 0.01), loud = StandardVoiceIndicator.step(for: 0.5)
        #expect(quiet >= 0.25 && quiet < loud && loud <= 1)
        #expect([quiet, loud].allSatisfy { ($0 * 4).rounded() == $0 * 4 }, "Steps, so the symbol does not flicker")
    }

    @Test func appliedDiagnosticsSummarizeCallAndInvitationInOrder() {
        let model = AppTestSupport.makeHarness().viewModel
        let group = IntercomSeedData.recentGroups[0]
        model.selectedGroup = group
        let rows = model.diagnosticsAppliedRows
        #expect(rows.map(\.id) == ["call", "invite"])
        #expect(rows.map(\.title) == ["Call", "Invite"])
        #expect(rows.first?.summary == "CALL \(model.connectionLabel)")
        let detail = "GROUP \(group.id.uuidString.prefix(8)) / MEMBERS \(group.members.count)"
        #expect(rows.map(\.detail) == [detail, detail])
    }

    @Test func appliedCallShowsTheStateOfTheGroupBeingViewed() throws {
        let model = AppTestSupport.makeHarness().viewModel
        let active = IntercomSeedData.recentGroups[0]
        let other = IntercomSeedData.recentGroups[1]
        model.activeGroupID = active.id
        model.connectionState = .localConnected
        model.selectGroup(active, connectIfIdle: false)
        #expect(model.diagnosticsAppliedRows.first?.summary == "CALL Local Connected")

        model.selectGroup(other, connectIfIdle: false)
        let call = try #require(model.diagnosticsAppliedRows.first)
        #expect(call.summary == "CALL Idle")
        #expect(call.detail == "GROUP \(other.id.uuidString.prefix(8)) / MEMBERS \(other.members.count)")
        #expect(model.activeGroupID == active.id)
        #expect(model.connectionLabel == "Local Connected")

        model.selectGroup(active, connectIfIdle: false)
        #expect(model.diagnosticsAppliedRows.first?.summary == "CALL Local Connected")
    }

    @Test func diagnosticsReportOnlyTheGraphActuallyProcessingAudio() async {
        let harness = AppTestSupport.makeHarness()
        #expect(harness.viewModel.audioMixerSnapshot == harness.viewModel.audioPipeline.snapshot)
        harness.viewModel.selectGroup(IntercomSeedData.recentGroups[0])
        harness.callSession.authenticate(["member-108"])
        await AppTestSupport.waitUntil { harness.viewModel.isAudioReady }
        harness.viewModel.publishRuntimePackageReports(force: true)
        #expect(harness.viewModel.audioMixerSnapshot == harness.viewModel.audioPipeline.snapshot)
        harness.viewModel.disconnect()
    }

    @Test func networkDiagnosticsKeepObservationsAndClearOnDisconnect() {
        let harness = AppTestSupport.makeHarness()
        let model = harness.viewModel
        #expect(model.networkDiagnostics == nil)
        let route = RTCRouteNetworkDiagnostics(route: .webRTC,
            statistics: .init(roundTripTime: 0.025, bufferedBytes: 128, unavailableReason: "Loss unavailable"))
        let peer = PeerID(rawValue: "network-observation-peer")
        let receiver = PeerID(rawValue: "network-observation-local")
        let path = RTCObservedPeerPath(peerID: peer, route: .multipeer, path: [peer, receiver], observedAt: 10)
        let latest = RTCNetworkDiagnostics(routes: [route], peers: [path])
        #expect(RTCNetworkDiagnostics().observedPeerCount(on: .multipeer) == nil)
        #expect(latest.observedPeerCount(on: .multipeer) == 1)
        #expect(latest.observedPeerCount(on: .webRTC) == 0)
        model.handleTransportEvent(.networkDiagnostics(latest))
        #expect(model.networkDiagnostics == latest)
        #expect(model.networkDiagnostics?.routes.first?.statistics.packetLoss == nil)
        let older = RTCNetworkDiagnostics(generatedAt: 0, routes: [route])
        model.handleTransportEvent(.networkDiagnostics(older))
        #expect(model.networkDiagnostics == older)
        #expect(model.networkDiagnostics?.observedPeerCount(on: .multipeer) == nil)
        model.selectGroup(IntercomSeedData.recentGroups[0])
        model.handleTransportEvent(.routesChanged(.init(activeRoute: .webRTC, mediaRoute: .webRTC,
            availableRoutes: [.webRTC], isHandoverInProgress: false)))
        #expect(model.availableCallRoutes == [.webRTC])
        model.handleTransportEvent(.routeMetrics(.init(route: .webRTC, jitter: 0.006)))
        #expect(model.lastRouteMetrics?.jitter == 0.006)
        model.handleTransportEvent(.disconnected)
        #expect(model.availableCallRoutes.isEmpty)
        #expect(model.networkDiagnostics == nil)
        #expect(model.lastRouteMetrics == nil)
    }

    @Test func receiveMixCountsOnlyRoutedPeerBusesAndUsesTheirAudioEvidence() {
        let now: TimeInterval = 100
        var input = DiagnosticsInput(AppTestSupport.makeHarness().viewModel, now: now)
        input.isAudioReady = true
        input.authenticatedPeerCount = 3
        input.receivedVoicePacketCount = 8
        input.audioMixerSnapshot.outputBusID = "engine-output"
        input.audioMixerSnapshot.routes = [
            .init(sourceBusID: "rx-peer-first", destinationBusID: "rx-master"),
            .init(sourceBusID: "rx-peer-second", destinationBusID: "rx-master"),
            .init(sourceBusID: "rx-output", destinationBusID: "rx-master"),
            .init(sourceBusID: "rx-peer-third", destinationBusID: "rx-output"),
            .init(sourceBusID: "rx-master", destinationBusID: "rx-output")
        ]
        func presentation() -> ReceivePipelinePresentation { .init(input: input) }
        #expect(presentation().receiveMixStep.detail == "2 routes → rx-master")
        #expect(presentation().receiveOutputMix.sourceBusCount == 2)
        #expect(presentation().receiveMixStep.state == .waiting)
        #expect(presentation().receivePeerStates["first"] == .waiting)
        #expect(presentation().receivePeerStates["third"] == nil)

        input.audioMixerSnapshot.buses = [
            .init(id: "rx-peer-first", volume: 1, sourceCount: 1, effectCount: 0,
                    sources: [
                        .init(
                            id: "pcm", typeName: "MixerPCMSource", index: 0, inputBusIndex: 0,
                            scheduledFrameCount: 1)
                    ])
        ]
        #expect(presentation().receivePeerStates["first"] == .waiting)
        input.audioMixerSnapshot.buses[0].sources[0].lastScheduledAt = now - 2.01
        #expect(presentation().peerPlayoutStep(for: "first").state == .waiting)
        input.audioMixerSnapshot.buses[0].sources[0].lastScheduledAt = now - 2
        #expect(presentation().peerPlayoutStep(for: "first").state == .passing)
        #expect(presentation().peerPlayoutStep(for: "first").detail == "Last schedule · 2s ago")
        #expect(presentation().receivePeerStates["second"] == .waiting)
        #expect(presentation().receiveMixStep.state == .passing)
        #expect(presentation().outputStep.state == .waiting)

        input.audioMixerSnapshot.routes.removeFirst()
        #expect(presentation().receivePeerStates["first"] == nil)
        #expect(presentation().receiveMixStep.detail == "1 route → rx-master")
        #expect(presentation().receiveMixStep.state == .waiting)
    }

    @Test(arguments: ["", "rx-master", "rx-peer-相手/é"])
    func receivePeerBusPreservesTheCompletePeerID(peerID: String) {
        let id = AppAudioReceiver.peerBusID(for: peerID)
        #expect(id == "rx-peer-\(peerID)")
        #expect(AppAudioReceiver.peerID(fromBusID: id) == peerID)
        #expect(AppAudioReceiver.peerID(fromBusID: "rx-master") == nil)
        #expect(AppAudioReceiver.peerID(fromBusID: "rx-output") == nil)
    }

    @Test func isolationConfigurationReportMatchesTheAppliedEffect() async throws {
        let harness = AppTestSupport.makeHarness()
        harness.viewModel.selectGroup(IntercomSeedData.recentGroups[0])
        harness.callSession.authenticate(["member-108"])
        await AppTestSupport.waitUntil { harness.viewModel.isAudioReady }
        defer { harness.viewModel.disconnect() }
        for enabled in [true, false, true] {
            harness.viewModel.setSoundIsolationEnabled(enabled)
            harness.viewModel.setReceiveMixSoundIsolationEnabled(enabled)
            let reports = harness.viewModel.makeRuntimePackageReports(generatedAt: 100)
            let runtimeKinds = reports.filter { $0.package == "SoundIsolation" }.map(\.kind)
            #expect(runtimeKinds.contains("receiveMasterRuntimeSnapshot"))
            #expect(runtimeKinds.contains("receivePeerRuntimeSnapshot:member-108"))
            #expect(runtimeKinds.contains("transmitRuntimeSnapshot"))
            for (kind, bus) in [("transmitConfiguration", AppAudioTransmitter.isolationBusID),
                                ("receiveMasterConfiguration", "rx-master")] {
                let report = try #require(reports.first { $0.package == "SoundIsolation" && $0.kind == kind })
                let configuration = try report.decodeJSON(VoiceIsolationConfiguration.self)
                let runtime = try #require(harness.viewModel.audioPipeline.isolationRuntimeSnapshots[bus])
                #expect(configuration == runtime.configuration)
                #expect(configuration.mix == 0.5, "Changing bypass preserves the configured mix")
                #expect(runtime.state == (enabled ? .active : .bypassed))
            }
        }
    }

    @Test func receivePeerDetailsUseCapturedValuesAndKeepPeerEffectsSeparate() throws {
        let model = AppTestSupport.makeHarness().viewModel
        model.selectedGroup = try IntercomGroup(name: "Peer Bus Test", members: [
            .init(id: "local", displayName: "Local"),
            .init(id: "first", displayName: "First", connectionState: .connected),
            .init(id: "second", displayName: "Second", connectionState: .connected)
        ])
        model.remoteOutputVolumes = ["first": 0.4, "second": 0.8]
        var input = DiagnosticsInput(model, now: 100)
        input.isAudioReady = true
        input.audioMixerSnapshot.buses = [
            .init(id: "rx-peer-first", volume: 1, sourceCount: 0, effectCount: 2, effectChain: [
                effect("isolation", "Isolation", .active, index: 0),
                effect("limiter", "Limiter", .bypassed, index: 1)
            ]),
            .init(id: "rx-peer-second", volume: 1, sourceCount: 0, effectCount: 0)
        ]
        let presentation = ReceivePipelinePresentation(input: input)
        model.remoteOutputVolumes["first"] = 0.9
        input.audioMixerSnapshot.buses.removeAll()
        let first = presentation.peerDetail(for: "first"), second = presentation.peerDetail(for: "second")
        #expect(first.effectStages.map(\.id) == ["isolation", "limiter"])
        #expect(first.effectStages.map(\.runtimeState) == ["active", "bypassed"])
        #expect(second.effectStages.isEmpty)
        #expect(presentation.peerBusStep(for: "first", detail: first).detail == "Volume 40% / 2 FX")
        #expect(presentation.peerBusStep(for: "second", detail: second).detail == "Volume 80% / No effects")
        #expect(first.paths == "Path not measured")
        #expect(first.age == nil)
        #expect(ReceivePipelinePresentation(input: input).peerDetail(for: "first").effectStages.isEmpty)

        #if os(iOS)
        try renderPeerBus(presentation, width: 320, size: .accessibility5)
        try renderPeerBus(presentation, width: 390, size: .large)
        #elseif os(macOS)
        try renderPeerBus(presentation, width: 520, size: .large)
        try renderPeerBus(presentation, width: 640, size: .large)
        #endif
    }

    private func effect(_ id: String, _ name: String, _ state: MixerEffectState, index: Int) -> MixerEffectSnapshot {
        .init(id: id, typeName: name, index: index, state: state,
            parameters: [.init(id: "name", value: name), .init(id: "detail", value: "Voice processing")])
    }

    private func renderPeerBus(_ presentation: ReceivePipelinePresentation, width: Int, size: DynamicTypeSize) throws {
        let view = DiagnosticsReceiveDetails(presentation: presentation, expandedStage: .constant("first"))
            .padding()
            .frame(width: CGFloat(width))
            .background(AppColorPalette.listScreenBackground)
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: view)
        #if os(iOS)
        // Record the full accessibility layout without doubling the already tall PNG.
        renderer.scale = 1
        Attachment.record(try #require(renderer.uiImage?.pngData()), named: "peer-bus-\(width).png")
        #elseif os(macOS)
        renderer.scale = 2
        Attachment.record(try #require(renderer.nsImage?.tiffRepresentation), named: "peer-bus-\(width).tiff")
        #endif
    }

    @Test func pluginFramesSitInTheBusThatRunsThem() {
        let model = AppTestSupport.makeHarness().viewModel
        var input = DiagnosticsInput(model)
        let isolation = MixerEffectSnapshot(id: "sound-isolation", typeName: "SoundIsolation", index: 0,
                                            state: .bypassed)
        let fader = MixerEffectSnapshot(id: "master-fader", typeName: "Fader", index: 1, state: .active)
        let limiter = MixerEffectSnapshot(id: "peak-limiter", typeName: "PeakLimiter", index: 0, state: .active)
        input.audioMixerSnapshot = AudioMixerSnapshot(
            busIDs: [AppAudioReceiver.mixBusID, AppAudioReceiver.outputBusID],
            buses: [
                MixerBusSnapshot(id: AppAudioReceiver.mixBusID, volume: 1, sourceCount: 0, effectCount: 2,
                                 effectChain: [isolation, fader]),
                MixerBusSnapshot(id: AppAudioReceiver.outputBusID, volume: 1, sourceCount: 1, effectCount: 1,
                                 effectChain: [limiter])
            ],
            routes: [], outputBusID: AppAudioReceiver.outputBusID)
        input.transmitIsolationEffectChainSnapshot = .init(id: AppAudioTransmitter.isolationBusID,
                                                           effects: [isolation])
        let receive = ReceivePipelinePresentation(input: input)
        let transmit = TransmitPipelinePresentation(input: input)

        #expect(receive.mixBusEffectStages.map(\.id) == ["sound-isolation", "master-fader"])
        #expect(receive.outputBusEffectStages.map(\.id) == ["peak-limiter"])
        #expect(transmit.transmitIsolationStages.map(\.id) == ["sound-isolation"])
        // No package reports whether a plugin handled packets yet; only a bypass says audio passes through.
        let stages = receive.mixBusEffectStages + receive.outputBusEffectStages
        #expect(stages.map(\.processingDetail)
            == ["Bypassed · audio passes through", "Not measured", "Not measured"])
    }

    @Test func verdictNamesTheFirstStoppedThenWaitingStageWithItsReason() {
        func step(_ title: String, _ state: PipelineStepState, _ detail: String = "") -> PipelineStep {
                PipelineStep(
                    id: title, package: "", title: title, detail: detail, icon: "", state: state,
                    accessibilityIdentifier: title)
        }
        #expect(PipelineVerdict(steps: [step("Session", .passing), step("Input", .passing)])
            == PipelineVerdict(steps: [step("A", .passing)]))
        #expect(PipelineVerdict(steps: [step("Session", .passing)]).text == "Passing")
        #expect(PipelineVerdict(steps: [step("Session", .passing)]).reason == nil)
            let waiting = PipelineVerdict(steps: [
                step("Session", .passing), step("VAD", .waiting, "Not speaking"), step("Codec", .idle)
            ])
        #expect(waiting.state == .waiting)
        #expect(waiting.text == "Waiting at VAD")
        #expect(waiting.reason == "Not speaking")
            let blocked = PipelineVerdict(steps: [
                step("Session", .waiting, "Joining"), step("Input", .blocked, "Audio device disconnected.")
            ])
        #expect(blocked.text == "Blocked at Input")
        #expect(blocked.reason == "Audio device disconnected.")
        #expect(PipelineVerdict(steps: [step("Output", .muted, "Muted")]).text == "Muted at Output")
        #expect(PipelineVerdict(steps: [step("Session", .idle), step("Input", .idle)]).text == "Idle")
            #expect(
                PipelineVerdict(steps: [step("Session", .passing), step("Codec", .idle, "Media Idle")]).text
                    == "Idle at Codec")
    }

}
