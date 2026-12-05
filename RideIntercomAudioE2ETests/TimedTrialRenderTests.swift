#if os(iOS)
import AVFAudio
import Darwin
import Foundation
import XCTest
@testable import RideIntercom

extension AudioE2ETests {
    @MainActor
    func verifyTimedTrial(_ pair: AudioE2EPair) async throws {
        let endpoint = pair.endpoint
        let model = endpoint.viewModel
        let call = model.currentCallReference
        XCTAssertTrue(model.isMuted)
        var evidence: [String: Any] = [:]
        for sender in ["a", "b"] {
            let sending = endpoint.run.role == sender
            endpoint.audio.probe.reset(recordsRenderClock: true)
            try await pair.barrier.meet("timed-render-ready-" + sender)
            let localStart = AVAudioTime.seconds(forHostTime: mach_absolute_time())
            if sending { XCTAssertTrue(model.setCallMuted(false, for: call)) }
            let remote = try await pair.barrier.exchange(
                "timed-render-start-" + sender, value: sending ? String(localStart) : "receive")
            let start = sending ? localStart : try XCTUnwrap(Double(remote))
            let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
            try await Task.sleep(for: .seconds(max(0, start + 8 - now)))
            XCTAssertEqual(model.currentCallReference, call)
            XCTAssertTrue(model.isMuted)
            XCTAssertEqual(model.authenticatedPeerIDs.count, 1)
            XCTAssertTrue(model.isCallMediaStarted && model.isAudioReady)
            if !sending { evidence = try timedTrialOutput(endpoint, sender: sender, start: start) }
            try await pair.barrier.meet("timed-render-finished-" + sender)
        }
        evidence["scenario"] = "timed-trial-render"
        evidence["role"] = endpoint.run.role
        evidence["transport"] = endpoint.run.transport
        try addAudioE2EJSONAttachment(evidence, name: "timed-trial-render")
    }

    @MainActor
    private func timedTrialOutput(_ endpoint: AudioE2EEndpoint, sender: String, start: Double) throws -> [String: Any] {
        let timed = endpoint.audio.probe.finishTimedRecording()
        let firstOutput = try XCTUnwrap(timed.firstHostTime)
        let lastBlock = try XCTUnwrap(timed.blocks?.last)
        let rendered = timed.audio
        XCTAssertEqual(rendered.invalid, 0)
        let clockEnd = lastBlock.hostTime + Double(lastBlock.frameCount) / rendered.rate
        let sampleEnd = firstOutput + Double(rendered.samples.count) / rendered.rate
        XCTAssertLessThan(abs(clockEnd - sampleEnd), 0.05, "Native rendering must keep advancing through the trial")
        let recordedOffset = start - firstOutput
        func interval(_ begin: Double, _ end: Double) throws -> [Float] {
            let lower = Int(((recordedOffset + begin) * rendered.rate).rounded())
            let upper = Int(((recordedOffset + end) * rendered.rate).rounded())
            try XCTUnwrap(lower >= 0 && upper > lower && upper <= rendered.samples.count ? true : nil,
                          "Expected continuous render coverage through the measurement")
            return Array(rendered.samples[lower..<upper])
        }
        let expected = AudioE2ENetworkRun.deadlineTone(for: sender)
        let own = AudioE2ENetworkRun.deadlineTone(for: endpoint.run.role)
        let levels = try [1.0, 2.0, 3.0, 4.0].map { time in
            ToneIntegrity.measure(samples: try interval(time, time + 0.25),
                                  rate: rendered.rate, frequencies: [expected, own]).amplitudes
        }
        XCTAssertTrue(levels.allSatisfy { $0.count == 2 && $0[0] > 0.012 && $0[0] > $0[1] * 4 },
                      "Expected the other endpoint's fixture throughout the send window")
        let latePeak = try XCTUnwrap(interval(6, 7.5).map(abs).max())
        XCTAssertLessThanOrEqual(latePeak, 0.003, "Expected silence after the send window and render allowance")
        return ["receivedToneHz": expected, "activeToneAmplitudes": levels.map { $0.first ?? 0 }, "latePeak": latePeak]
    }
}
#endif
