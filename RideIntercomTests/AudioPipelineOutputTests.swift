import AVFAudio
import AudioCore
import AudioMixer
import Codec
import Foundation
import PeakLimiter
import RTC
import SessionManager
import SoundIsolation
import Synchronization
import Testing
import VADGate

@testable import RideIntercom

#if os(iOS)
    import SwiftUI
#endif

extension AppTests.AudioPipelineTests {
    @Test func receivePlayoutDiagnosticsKeepsTheAdjustmentWithItsPeer() throws {
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 480)
        let pipeline = AppAudioPipeline(makeEngine: { engine })
        let model = AppTestSupport.makeHarness(localMemberID: "local", audioPipeline: pipeline).viewModel
        try pipeline.rebuild(
            configuration: .init(receiveMaximumBufferedDuration: 0.12, receivePlayoutDelay: 0.002), peerIDs: ["a", "b"])
        defer { pipeline.stop() }
        model.isAudioReady = true
        model.selectedGroup = try IntercomGroup(
            name: "RX playout",
            members: [
                GroupMember(id: "local", displayName: "Local"),
                GroupMember(
                    id: "a", displayName: "Haruka", authenticationState: .authenticated, connectionState: .connected),
                GroupMember(
                    id: "b", displayName: "Kenta", authenticationState: .authenticated, connectionState: .connected),
                GroupMember(
                    id: "c", displayName: "Mika", authenticationState: .authenticated, connectionState: .connected)
            ])

        let payload = PCM16Codec.encode(Array(repeating: Float(0.2), count: 480))
        func receive(_ peer: String, sequence: UInt64, capturedAt: TimeInterval) throws {
            let packet = RTCAudioPacket(
                sequenceNumber: sequence, codec: .pcm16, format: RTCAudioFormat(sampleRate: 48_000, channelCount: 1),
                capturedAt: capturedAt, sampleCount: 480, payload: payload)
            _ = try pipeline.processReceivedAudioPacket(.init(peerID: PeerID(rawValue: peer), packet: packet))
        }
        try receive("a", sequence: 0, capturedAt: 1_000)
        try receive("b", sequence: 0, capturedAt: 1_000)
        for _ in 0..<30 { try #require(engine.renderOffline(480, to: buffer) == .success) }
        try receive("a", sequence: 1, capturedAt: 1_000.36)
        model.refreshPackageRuntimeSnapshots()
        try verifyPlayout(model, pipeline: pipeline) { try receive("a", sequence: 0, capturedAt: 1_001) }
    }

    private func verifyPlayout(_ model: IntercomViewModel, pipeline: AppAudioPipeline,
                               rejoin: () throws -> Void) throws {
        let input = DiagnosticsInput(model)
        let sourceA = try #require(input.mixerBusSnapshot(id: "rx-peer-a")?.sources.first)
        let sourceB = try #require(input.mixerBusSnapshot(id: "rx-peer-b")?.sources.first)
        #expect(sourceA.playoutAdjustmentCount == 1)
        #expect(sourceB.playoutAdjustmentCount == 0)
        #expect(sourceA.playbackResetCount == 0)
        #expect(input.mixerBusSnapshot(id: "rx-peer-c") == nil)
        let presentation = ReceivePipelinePresentation(input: input)
        #expect(presentation.peerPlayoutStep(for: "a").state == .passing)
        #expect(presentation.peerPlayoutStep(for: "a").detail ==
            "12 ms queued / Adjustments: 1 / Resets: 0 / Last schedule · 0s ago")
        #expect(presentation.peerPlayoutStep(for: "b").detail ==
            "0 ms queued / Adjustments: 0 / Resets: 0 / Last schedule · 0s ago")
        #expect(presentation.peerPlayoutStep(for: "c").detail == "Not measured")
        #expect(presentation.receiveMixStep.detail == "2 routes → rx-master")
        #if os(iOS)
            try attachPlayout(presentation: presentation)
        #endif
        try pipeline.stopReceivePeer("a")
        model.refreshPackageRuntimeSnapshots()
        var rejoined = ReceivePipelinePresentation(input: DiagnosticsInput(model, now: input.capturedAt))
        #expect(rejoined.peerPlayoutStep(for: "a").state == .waiting)
        #expect(rejoined.peerPlayoutStep(for: "a").detail == "Not measured")
        #expect(rejoined.peerPlayoutStep(for: "b") == presentation.peerPlayoutStep(for: "b"))
        try rejoin()
        model.refreshPackageRuntimeSnapshots()
        rejoined = ReceivePipelinePresentation(input: DiagnosticsInput(model))
        #expect(rejoined.peerPlayoutStep(for: "a").state == .passing)
        #expect(rejoined.peerPlayoutStep(for: "a").detail.contains("Adjustments: 0 / Resets: 0 / Last schedule"))
    }

    @Test func receiveDiagnosticsKeepDecodeFailureWithTheAffectedPeer() async throws {
        let pipeline = AppAudioPipeline(makeEngine: OfflineAudioDriver().makeEngine)
        let model = AppTestSupport.makeHarness(audioPipeline: pipeline).viewModel
        var heardFirst = false
        var heardSecond = false
        pipeline.onOutputFrame = { frame in
            heardFirst = heardFirst || frame.samples.contains { $0 > 0.05 }
            heardSecond = heardSecond || frame.samples.contains { $0 < -0.05 }
        }
        try pipeline.rebuild(configuration: .init(transmitSoundIsolationEnabled: false), peerIDs: ["first", "second"])
        defer { pipeline.stop() }
        model.isAudioReady = true
        func presentation() -> ReceivePipelinePresentation { .init(input: DiagnosticsInput(model)) }

        let frame = PCMFrame(sequenceNumber: 0, format: .intercomMixer,
                             samples: Array(repeating: 0.2, count: 480))
        let reply = PCMFrame(sequenceNumber: 1, format: .intercomMixer,
                            samples: Array(repeating: -0.2, count: 480))
        let first = try AppTestSupport.receivedAudioPacket(peerID: "first", frame: frame, codec: .pcm16)
        let second = try AppTestSupport.receivedAudioPacket(peerID: "second", frame: reply, codec: .pcm16)
        var damaged = second
        damaged.packet.payload = Data([0xff])
        #expect(presentation().peerDecodeStep(for: "second").state == .waiting)
        try pipeline.processReceivedAudioPacket(first)
        #expect(throws: (any Error).self) { try pipeline.processReceivedAudioPacket(damaged) }

        let failure = presentation()
        #expect(failure.codecDecodeStep.state == .passing)
        #expect(failure.peerDecodeStep(for: "first").state == .passing)
        #expect(!failure.peerDecodeStep(for: "first").detail.contains("Decode errors"))
        #expect(failure.peerDecodeStep(for: "second").state == .blocked)
        #expect(failure.peerDecodeStep(for: "second").detail.contains("Decode errors 1 / Last error"))
        #expect(pipeline.receivePlayoutDiagnostics(peerID: "second")?.bufferedDuration == 0)
        #if os(iOS)
            try attachPeerDecodeFailure(model, mixer: pipeline.snapshot)
        #endif
        await AppTestSupport.waitUntil { heardFirst }
        try #require(heardFirst)

        try await Task.sleep(for: .milliseconds(2_100))
        #expect(presentation().peerDecodeStep(for: "first").state == .waiting)
        #expect(presentation().peerDecodeStep(for: "second").state == .waiting)
        heardSecond = false
        try pipeline.processReceivedAudioPacket(second)
        let recovered = presentation()
        #expect(recovered.peerDecodeStep(for: "first").state == .waiting)
        #expect(recovered.peerDecodeStep(for: "second").state == .passing)
        #expect(recovered.peerDecodeStep(for: "second").detail.hasPrefix("PCM 1 / Last PCM · PCM"))
        await AppTestSupport.waitUntil { heardSecond }
        try #require(heardSecond)

        try pipeline.stopReceivePeer("second")
        #expect(presentation().peerDecodeStep(for: "second").detail.hasPrefix("No PCM observed"))
        #expect(presentation().peerDecodeStep(for: "first").detail.hasPrefix("PCM 1 / Last PCM · PCM"))
    }

    #if os(iOS)
        private func attachPeerDecodeFailure(_ model: IntercomViewModel, mixer: AudioMixerSnapshot) throws {
            model.selectedGroup = try IntercomGroup(
                name: "RX decode",
                members: [
                    GroupMember(id: "local", displayName: "Local"),
                    GroupMember(id: "first", displayName: "Haruka", authenticationState: .authenticated,
                                connectionState: .connected),
                    GroupMember(id: "second", displayName: "Kenta", authenticationState: .authenticated,
                                connectionState: .connected)
                ])
            model.audioMixerSnapshot = mixer
            let presentation = ReceivePipelinePresentation(input: DiagnosticsInput(model))
            for (name, size) in [("standard", DynamicTypeSize.large), ("accessibility", .accessibility5)] {
                let view = DiagnosticsReceiveDetails(presentation: presentation, expandedStage: .constant("second"))
                    .dynamicTypeSize(size).frame(width: 370).padding().background(AppColorPalette.listScreenBackground)
                let renderer = ImageRenderer(content: view)
                Attachment.record(try #require(renderer.uiImage?.pngData()), named: "rx-peer-decode-\(name).png")
            }
        }
    #endif

    @Test func actualOutputLimiterProtectsCombinedPeersAfterOverallReceiveGain() async throws {
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let pipeline = AppAudioPipeline(makeEngine: { engine })
        var rendered: [Float] = []
        pipeline.onOutputFrame = { rendered += $0.samples }
        try pipeline.rebuild(configuration: AppAudioPipelineConfiguration(overallOutputVolume: 2), peerIDs: ["a", "b"])
        defer { pipeline.stop() }
        let model = AppTestSupport.makeHarness().viewModel
        model.isAudioReady = true
        model.overallOutputVolume = 2
        model.authenticatedPeerIDs = ["a", "b"]
        try configureMixedGroup(model)
        func presentation() -> ReceivePipelinePresentation {
            model.audioMixerSnapshot = pipeline.snapshot
            return .init(input: DiagnosticsInput(model))
        }

        #expect(presentation().receivePeerStates == ["a": .waiting, "b": .waiting])
        #expect(presentation().receiveMixStep.detail == "2 routes → rx-master")
        #expect(presentation().outputBusStep.detail.hasPrefix("2 in /"))
        let wave = (0..<48_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 48_000)) * 0.9 }
        let packet = RTCAudioPacket(
            sequenceNumber: 0, codec: .pcm16, format: RTCAudioFormat(sampleRate: 48_000, channelCount: 1),
            capturedAt: 0, sampleCount: wave.count, payload: PCM16Codec.encode(wave))
        try receiveMixedPeers(pipeline: pipeline, packet: packet, model: model, presentation: presentation)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        for _ in 0..<60 {
            _ = try engine.renderOffline(1024, to: buffer)
            await Task.yield()
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(!rendered.isEmpty)
        #expect(rendered.allSatisfy { $0.isFinite && abs($0) <= 1.01 })
        #expect(rendered.contains { abs($0) > 0.2 })
        try await checkMixedOutput(
            pipeline: pipeline, engine: engine, packet: packet, wave: wave,
            presentation: presentation)
        #if os(iOS)
            try attachMix(model: model, name: "one-peer-resumed")
        #endif
        rendered.removeAll(keepingCapacity: true)
        for _ in 0..<12 {
            #expect(try engine.renderOffline(1024, to: buffer) == .success)
            await Task.yield()
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(rendered.contains { abs($0) > 0.2 })
        try pipeline.stopReceivePeer("a")
        #expect(presentation().receivePeerStates == ["b": .passing])
    }

    @Test func actualTransmitDynamicsChangesPCMBeforeEncoding() async throws {
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let pipeline = AppAudioPipeline(makeEngine: { engine })
        let collected = Mutex<[Float]>([])
        pipeline.onTransmitPacket = { packet in
            do {
                let samples = try AppAudioCodecBridge.decode(packet).samples
                collected.withLock { $0 += samples }
            } catch { Issue.record("Effect output could not be decoded: \(error)") }
        }
        try pipeline.rebuild(
            configuration: AppAudioPipelineConfiguration(
                rtcSendFormat: .intercomMixer, transmitSoundIsolationEnabled: false), peerIDs: [])
        defer { pipeline.stop() }
        let wave = (0..<48_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 48_000)) * 0.8 }
        try pipeline.processCapturedFrame(
            PCMFrame(sequenceNumber: 0, format: .intercomMixer, capturedAt: 0, samples: wave))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        for _ in 0..<60 {
            _ = try engine.renderOffline(1024, to: buffer)
            await Task.yield()
        }
        try await Task.sleep(for: .milliseconds(20))
        let rendered = collected.withLock { $0 }
        #expect(rendered.count > 24_000)
        let steady = Array(rendered.dropFirst(12_000).prefix(24_000))
        let rms = AudioLevelMeter.rmsLevel(samples: steady)
        #expect(rms > 0.02)
        #expect(rms < 0.5)  // Input RMS is about 0.566; the real Dynamics unit compresses it.
    }

    @Test func effectGraphStartFailureReleasesNodesAndCanRetry() throws {
        let failing = FailingEffectGraphEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        try failing.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let working = AVAudioEngine()
        try working.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        var first = true
        let pipeline = AppAudioPipeline(makeEngine: {
            defer { first = false }
            return first ? failing : working
        })
        #expect(throws: (any Error).self) {
            try pipeline.rebuild(configuration: AppAudioPipelineConfiguration(), peerIDs: ["a"])
        }
        #expect(pipeline.snapshot.busIDs.isEmpty)
        #expect(pipeline.isolationRuntimeSnapshots.isEmpty)
        #expect(pipeline.outputLimiterRuntimeSnapshot == nil)
        try pipeline.rebuild(configuration: AppAudioPipelineConfiguration(), peerIDs: ["a"])
        #expect(pipeline.outputLimiterRuntimeSnapshot?.state == .active)
        pipeline.stop()
        #expect(pipeline.isolationRuntimeSnapshots.isEmpty)
        #expect(pipeline.outputLimiterRuntimeSnapshot == nil)
    }

    @Test func failedMixerRebuildReleasesGraphAndAllowsRetry() throws {
        let driver = OfflineAudioDriver()
        let pipeline = AppAudioPipeline(makeEngine: driver.makeEngine)
        try pipeline.rebuild(configuration: AppAudioPipelineConfiguration(), peerIDs: [])
        var invalid = AppAudioPipelineConfiguration()
        invalid.mixerFormat.sampleRate = 0
        #expect(throws: (any Error).self) { try pipeline.rebuild(configuration: invalid, peerIDs: []) }
        #expect(pipeline.snapshot.busIDs.isEmpty)
        try pipeline.rebuild(configuration: AppAudioPipelineConfiguration(), peerIDs: [])
        #expect(!pipeline.snapshot.busIDs.isEmpty)
        pipeline.stop()
    }

    @Test func codecChangesPreserveActiveMixerAndReceiveReservations() async throws {
        let harness = AppTestSupport.makeHarness()
        harness.viewModel.selectGroup(IntercomSeedData.recentGroups[0])
        harness.callSession.authenticate(["member-108"])
        await AppTestSupport.waitUntil { harness.viewModel.isAudioReady }
        defer { harness.viewModel.disconnect() }
        let engines = harness.audioDriver.createdEngineCount
        let frame = PCMFrame(
            sequenceNumber: 0, format: .intercomMixer, capturedAt: 0, samples: Array(repeating: 0.1, count: 960))
        harness.callSession.receive(
            try AppTestSupport.receivedAudioPacket(peerID: "member-108", frame: frame, codec: .pcm16))
        for codec: AudioCodecIdentifier in [.pcm16, .opus, .mpeg4AACELDv2] {
            harness.viewModel.setPreferredTransmitCodec(codec)
            harness.viewModel.setOpusBitRate(48_000)
            harness.viewModel.setAACELDv2BitRate(48_000)
            #expect(
                harness.audioDriver.createdEngineCount == engines,
                "Packet encoding changes must not reset render clocks")
            let receivedSource = try #require(
                harness.viewModel.audioPipeline.snapshot.buses.first { $0.id == "rx-peer-member-108" }?.sources.first)
            #expect(
                receivedSource.scheduledFrameCount == 1, "Changing transmit codec must retain already received audio")
            let expected = AppAudioCodecBridge.selectedRTCCodec(
                codec, options: .init(aacELDv2BitRate: 48_000, opusBitRate: 48_000))
            #expect(harness.viewModel.audioPipeline.audioPolicy.preferredCodecs.first == expected)
            #expect(harness.callSession.audioPolicies.last?.preferredCodecs.first == expected)
        }
    }

    #if os(iOS)
        private func attachPlayout(presentation: ReceivePipelinePresentation) throws {
            for size: DynamicTypeSize in [.large, .accessibility5] {
                let view = DiagnosticsReceiveDetails(
                    presentation: presentation, expandedStage: .constant("a")
                ).frame(width: 320).padding().background(AppColorPalette.listScreenBackground).environment(
                    \.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: view)
                renderer.scale = size.isAccessibilitySize ? 1 : 2
                let data = try #require(renderer.uiImage?.pngData())
                Attachment.record(
                    data, named: size == .large ? "rx-playout-standard.png" : "rx-playout-accessibility.png")
            }
        }

        private func attachMix(model: IntercomViewModel, name: String, size: DynamicTypeSize = .large) throws {
            let view = LiveReceivePipelineView(viewModel: model, expandedStage: .constant(nil)).frame(width: 370)
                .padding().background(AppColorPalette.listScreenBackground).environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: view)
            renderer.scale = size.isAccessibilitySize ? 1 : 2
            let data = try #require(renderer.uiImage?.pngData())
            Attachment.record(data, named: "rx-mix-\(name).png")
        }
    #endif

    private func checkMixedOutput(
        pipeline: AppAudioPipeline, engine: AVAudioEngine, packet: RTCAudioPacket, wave: [Float],
        presentation: () -> ReceivePipelinePresentation
    ) async throws {
        let output = try #require(pipeline.snapshot.buses.first { $0.id == "rx-output" })
        #expect(output.effectChain.last?.id == "peak-limiter")
        #expect(output.sinks.first?.id == "speaker-output")
        #expect(
            pipeline.snapshot.routes.contains { $0.sourceBusID == "rx-master" && $0.destinationBusID == "rx-output" })
        #expect(presentation().receivePeerStates == ["a": .passing, "b": .passing])
        try await Task.sleep(for: .milliseconds(2100))
        #expect(presentation().receivePeerStates == ["a": .waiting, "b": .waiting])
        #expect(presentation().receiveMixStep.state == .waiting)
        let nextPacket = RTCAudioPacket(
            sequenceNumber: 1, codec: .pcm16, format: packet.format,
            capturedAt: Double(engine.manualRenderingSampleTime) / 48_000, sampleCount: 480,
            payload: PCM16Codec.encode(Array(wave.prefix(480))))
        _ = try pipeline.processReceivedAudioPacket(
            ReceivedAudioPacket(peerID: PeerID(rawValue: "b"), packet: nextPacket))
        #expect(presentation().receivePeerStates == ["a": .waiting, "b": .passing])
        #expect(presentation().receiveMixStep.state == .passing)
    }

    private func configureMixedGroup(_ model: IntercomViewModel) throws {
        model.selectedGroup = try IntercomGroup(
            name: "RX mix",
            members: [
                GroupMember(id: "local", displayName: "Local"),
                GroupMember(
                    id: "a", displayName: "Haruka", authenticationState: .authenticated, connectionState: .connected),
                GroupMember(
                    id: "b", displayName: "Kenta", authenticationState: .authenticated, connectionState: .connected),
                GroupMember(id: "c", displayName: "Yu")
            ])
    }

    private func receiveMixedPeers(
        pipeline: AppAudioPipeline, packet: RTCAudioPacket, model: IntercomViewModel,
        presentation: () -> ReceivePipelinePresentation
    ) throws {
        for peer in ["a", "b"] {
            _ = try pipeline.processReceivedAudioPacket(
                ReceivedAudioPacket(peerID: PeerID(rawValue: peer), packet: packet))
            if peer == "a" {
                #expect(presentation().receivePeerStates == ["a": .passing, "b": .waiting])
                #if os(iOS)
                    try attachMix(model: model, name: "standard")
                    try attachMix(model: model, name: "accessibility", size: .accessibility5)
                #endif
            }
        }
    }

}
