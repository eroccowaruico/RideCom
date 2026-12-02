import Codec
import Foundation
import RTC
import SoundIsolation
import Synchronization
import XCTest
@testable import RideIntercom

private struct GroupIsolationChange {
    let switchTime: TimeInterval
    let enabled: Bool
    let amplitudes: [Double]
}

extension AudioE2ETests {
    @MainActor
    func testPeerIsolationLeavesOtherGroupAudioPlaying() async throws {
        continueAfterFailure = false
        let run = try AudioE2ENetworkRun(environment: ProcessInfo.processInfo.environment, memberRoles: ["a", "b", "c"])
        run.verifyConfiguration()
        XCTAssertTrue(run.startsFromSavedGroup)
        XCTAssertEqual(run.transport, "local")

        let frequencies = [600.0, 1100.0]
        let listens = run.role == "c"
        let frequency = run.role == "a" ? frequencies[0] : frequencies[1]
        let samples = (0..<48_000).map { Float(0.12 * sin(Double($0) * 2 * .pi * frequency / 48_000)) }
        let routes = try AudioE2ERouteFixture(run: run)
        let worker = try await startWorker(for: run)
        let audio = try AudioE2ENativeAudio(run: run, samples: samples)
        defer { audio.removeOutputProbe() }
        let storage = try AudioE2ECallStorage(run: run)
        defer { storage.cleanup() }
        let model = try await storage.makeViewModel(run: run, routes: routes, worker: worker, audio: audio)
        defer { model.disconnect() }
        let others = run.groupMembers.filter { $0.id != run.memberID }
        let selected = try XCTUnwrap(others.first?.id)
        try run.initial.apply(to: model, peerID: selected)
        let endpoint = AudioE2EEndpoint(run: run, audio: audio, worker: worker,
                                       directory: storage.directory, viewModel: model)
        try await endpoint.join(invitation: nil)
        let reference = try XCTUnwrap(model.currentCallReference)
        if listens { XCTAssertTrue(model.setCallMuted(true, for: reference)) }
        let peers = Set(others.map(\.id))
        try await waitUntil(seconds: 60, description: "Both group participants admitted", status: endpoint.status) {
            Set(model.authenticatedPeerIDs) == peers && model.isAudioReady && model.callAccessState.isEstablished
        }
        XCTAssertEqual(model.availableCallRoutes, [.multipeer])
        var evidence: [String: Any] = ["scenario": run.initial.id, "role": run.role, "transport": run.transport,
                                      "authenticatedPeers": peers.count, "codec": run.initial.codec]
        var switches: [[String: Any]] = []
        if listens {
            let untouched = try XCTUnwrap(others.last?.id)
            switches = try await observeGroupPeerIsolation(
                model: model, audio: audio, selected: selected, untouched: untouched, frequencies: frequencies
            )
            evidence["switches"] = switches
            XCTAssertEqual(Set(model.authenticatedPeerIDs), peers)
            XCTAssertTrue(model.isMuted)
        } else {
            // Leave enough time for the receiver to measure every switch after
            // all endpoints have reached audio admission.
            try await Task.sleep(for: .seconds(run.initial.seconds))
            XCTAssertGreaterThan(model.sentVoicePacketCount, 100)
            XCTAssertEqual(model.audioPipeline.codecRuntimeReport.selectedCodec.rawValue, run.initial.codec)
            XCTAssertFalse(model.audioPipeline.codecRuntimeReport.isFallback)
            evidence["sentPackets"] = model.sentVoicePacketCount
        }
        XCTAssertEqual(model.currentCallReference, reference)
        try recordGroupIsolationResult(evidence, switches: switches)
    }

    private func recordGroupIsolationResult(_ evidence: [String: Any], switches: [[String: Any]]) throws {
        try addAudioE2EJSONAttachment(evidence, name: "group-peer-isolation-measurement", options: [.sortedKeys])
        for change in switches {
            let minimum = try XCTUnwrap(change["minimumOtherAmplitudeRatio"] as? Double)
            XCTAssertGreaterThan(minimum, 0.7, "The other participant must still be audible during the switch")
        }
    }

    @MainActor
    private func observeGroupPeerIsolation(
        model: IntercomViewModel, audio: AudioE2ENativeAudio, selected: String, untouched: String,
        frequencies: [Double]
    ) async throws -> [[String: Any]] {
        let original = try XCTUnwrap(model.callSession.processReceivedAudio)
        let trace = NetworkAudioTrace(pipeline: model.audioPipeline, decodedProbe: audio.decodedProbe)
        let observe = trace.process
        model.callSession.processReceivedAudio = { packet in
            packet.peerID.rawValue == untouched ? observe(packet) : original(packet)
        }
        defer { model.callSession.processReceivedAudio = original }
        return try await checkGroupPeerIsolation(model: model, probe: audio.probe, receivedTrace: trace,
            peers: (selected, untouched), frequencies: frequencies)
    }

    @MainActor
    private func checkGroupPeerIsolation(
        model: IntercomViewModel, probe: RenderedAudioProbe, receivedTrace: NetworkAudioTrace,
        peers: (selected: String, untouched: String), frequencies: [Double]
    ) async throws -> [[String: Any]] {
        let (selected, untouched) = peers
        try await waitUntil(
            seconds: 15, description: "Decoded audio from both senders",
            status: { "Waiting for PCM on both receive paths" }, condition: {
            let counts = model.audioPipeline.receiveDecodeDiagnostics.peerCounts
            return (counts[selected]?.pcmPackets ?? 0) > 50 && (counts[untouched]?.pcmPackets ?? 0) > 50
        })
        probe.reset(recordsRenderClock: true)
        func steadyAmplitudes() async throws -> [Double] {
            try await Task.sleep(for: .milliseconds(650))
            let start = probe.sampleCount
            try await Task.sleep(for: .milliseconds(500))
            let recording = probe.snapshot()
            let signal = Array(recording.samples.dropFirst(start))
            let values = ToneIntegrity.measure(
                samples: signal, rate: recording.rate, frequencies: frequencies
            ).amplitudes
            XCTAssertEqual(values.count, frequencies.count)
            XCTAssertTrue(values.allSatisfy { $0 >= 0.012 })
            return values
        }

        let baseline = try await steadyAmplitudes()
        var changes: [GroupIsolationChange] = []
        for enabled in [true, false, true, false] {
            let switchTime = ProcessInfo.processInfo.systemUptime
            model.setRemoteSoundIsolationEnabled(peerID: selected, enabled: enabled)
            let amplitudes = try await steadyAmplitudes()
            model.refreshPackageRuntimeSnapshots()
            let states = model.audioPipeline.isolationRuntimeSnapshots
            XCTAssertEqual(states["rx-peer-\(selected)"]?.state, enabled ? .active : .bypassed)
            XCTAssertEqual(states["rx-peer-\(untouched)"]?.state, .bypassed)
            XCTAssertEqual(states["rx-master"]?.state, .bypassed)
            let presentation = ReceivePipelinePresentation(input: DiagnosticsInput(model))
            XCTAssertEqual(presentation.peerPlayoutStep(for: selected).state, .passing)
            XCTAssertEqual(presentation.peerPlayoutStep(for: untouched).state, .passing)
            if enabled { XCTAssertLessThan(amplitudes[0], baseline[0] * 0.8) } else {
                XCTAssertEqual(amplitudes[0], baseline[0], accuracy: baseline[0] * 0.25)
            }
            XCTAssertEqual(amplitudes[1], baseline[1], accuracy: baseline[1] * 0.25)
            changes.append(.init(switchTime: switchTime, enabled: enabled, amplitudes: amplitudes))
        }
        let timed = probe.finishTimedRecording()
        try attachGroupSwitchOutput(timed, probe: probe, receivedTrace: receivedTrace)
        return try verifyGroupSwitchOutput(
            timed, changes: changes, baseline: baseline, untouchedFrequency: frequencies[1]
        )
    }

    private func attachGroupSwitchOutput(
        _ timed: RenderedAudioProbe.TimedRecording, probe: RenderedAudioProbe, receivedTrace: NetworkAudioTrace
    ) throws {
        let filename = "group-peer-isolation-output"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try probe.writeWAV(to: url, rendered: timed.audio)
        let audio = XCTAttachment(contentsOfFile: url)
        audio.name = filename; audio.lifetime = .keepAlways; add(audio)
        let trace = PacketTimingTrace(transmitted: [], received: receivedTrace.receivedTiming.withLock { $0 },
                                      steadyRenderClock: timed.blocks)
        let packetTiming = XCTAttachment(data: try JSONEncoder().encode(trace), uniformTypeIdentifier: "public.json")
        packetTiming.name = "group-peer-isolation-packet-timing"; packetTiming.lifetime = .keepAlways; add(packetTiming)
    }

    private func verifyGroupSwitchOutput(
        _ timed: RenderedAudioProbe.TimedRecording, changes: [GroupIsolationChange],
        baseline: [Double], untouchedFrequency: Double
    ) throws -> [[String: Any]] {
        let clock = try XCTUnwrap(timed.blocks)
        let rate = timed.audio.rate
        let width = Int(rate * 0.01)
        XCTAssertGreaterThan(width, 0)
        XCTAssertEqual(timed.audio.invalid, 0)
        func index(at time: Double) throws -> Int {
            let block = try XCTUnwrap(clock.last { $0.hostTime <= time })
            let offset = Int((time - block.hostTime) * rate)
            XCTAssertTrue((0...block.frameCount).contains(offset))
            return block.startSample + offset
        }
        return try changes.map { change in
            let start = try index(at: change.switchTime - 0.02)
            let end = try index(at: change.switchTime + 0.25)
            XCTAssertTrue(start >= 0 && end <= timed.audio.samples.count && end - start >= width)
            let hop = max(1, width / 2)
            let amplitudes = stride(from: start, through: end - width, by: hop).map { offset in
                ToneIntegrity.measure(samples: Array(timed.audio.samples[offset..<offset + width]),
                    rate: rate, frequencies: [untouchedFrequency]).amplitudes.first ?? 0
            }
            let weakest = try XCTUnwrap(amplitudes.indices.min { amplitudes[$0] < amplitudes[$1] })
            return ["enabled": change.enabled, "minimumOtherAmplitudeRatio": amplitudes[weakest] / baseline[1],
                    "switchHostTime": change.switchTime, "weakestWindowStartSample": start + weakest * hop,
                    "steadyTargetAmplitudeRatio": change.amplitudes[0] / baseline[0],
                    "steadyOtherAmplitudeRatio": change.amplitudes[1] / baseline[1]]
        }
    }
}
