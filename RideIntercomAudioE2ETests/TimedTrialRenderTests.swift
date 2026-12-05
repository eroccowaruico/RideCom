import AVFAudio
import CallControl
import Darwin
import Foundation
import RTC
import XCTest
@testable import RideIntercom

extension AudioE2ETests {
    #if os(iOS)
    @MainActor
    func verifyStandaloneTrialSender(
        _ model: IntercomViewModel, probe: RenderedAudioProbe, invitation: URL, directory: URL, route: RouteKind
    ) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let invitationFile = directory.appendingPathComponent("receiver-invitation.url")
        try Data(invitation.absoluteString.utf8).write(to: invitationFile, options: .atomic)
        try model.acceptInviteURL(invitation)
        let call = model.currentCallReference
        XCTAssertTrue(model.setCallMuted(true, for: call))
        try await waitUntil(seconds: 100, description: "Authenticated standalone trial sender",
                            status: { model.routeLabel }, condition: {
            model.availableCallRoutes == [route] && model.authenticatedPeerIDs.count == 1
                && model.isCallMediaStarted && model.isAudioReady
        })
        probe.reset(recordsRenderClock: true)
        try Data().write(to: directory.appendingPathComponent("receive-ready"), options: .atomic)
        let cutoffFile = directory.appendingPathComponent("runner-cutoff.json")
        try await waitUntil(seconds: 80, description: "Independent runner stopped",
                            status: { "Waiting for driver" },
                            condition: { FileManager.default.fileExists(atPath: cutoffFile.path) })
        let marker = try JSONDecoder().decode(TrialRunnerCutoff.self, from: Data(contentsOf: cutoffFile))
        try await Task.sleep(for: .seconds(max(0, marker.unmutedAt + 8 - Date().timeIntervalSince1970)))
        XCTAssertEqual(model.currentCallReference, call)
        XCTAssertEqual(model.availableCallRoutes, [route])
        XCTAssertEqual(model.authenticatedPeerIDs.count, 1)
        XCTAssertTrue(model.isMuted && model.isCallMediaStarted && model.isAudioReady)
        try verifyRunnerLossOutput(probe, marker: marker)
        let senderObserved = directory.appendingPathComponent("sender-observed")
        try await waitUntil(seconds: 15, description: "Sender verified after runner loss",
                            status: { "Waiting for sender evidence" },
                            condition: { FileManager.default.fileExists(atPath: senderObserved.path) })
        XCTAssertEqual(model.currentCallReference, call)
        XCTAssertEqual(model.availableCallRoutes, [route])
        XCTAssertEqual(model.authenticatedPeerIDs.count, 1)
    }

    private func verifyRunnerLossOutput(_ probe: RenderedAudioProbe, marker: TrialRunnerCutoff) throws {
        let recorded = probe.finishTimedRecording()
        let first = try XCTUnwrap(recorded.firstHostTime)
        let last = try XCTUnwrap(recorded.blocks?.last)
        let rendered = recorded.audio
        let outputStart = Date().timeIntervalSince1970 - AVAudioTime.seconds(forHostTime: mach_absolute_time()) + first
        let endByClock = last.hostTime + Double(last.frameCount) / rendered.rate
        XCTAssertLessThan(abs(endByClock - first - Double(rendered.samples.count) / rendered.rate), 0.05)
        XCTAssertEqual(rendered.invalid, 0)
        XCTAssertLessThan(marker.stoppedAt + 0.75, marker.unmutedAt + 5)
        func interval(_ begin: Double, _ end: Double) throws -> [Float] {
            let start = Int(((begin - outputStart) * rendered.rate).rounded())
            let stop = Int(((end - outputStart) * rendered.rate).rounded())
            try XCTUnwrap(start >= 0 && stop > start && stop <= rendered.samples.count ? true : nil)
            return Array(rendered.samples[start..<stop])
        }
        func tone(_ begin: Double, _ end: Double) throws -> Double {
            let samples = try interval(begin, end)
            return try XCTUnwrap(ToneIntegrity.measure(samples: samples, rate: rendered.rate, frequencies: [600])
                .amplitudes.first)
        }
        let before = try tone(marker.unmutedAt + 0.6, marker.unmutedAt + 1.1)
        let after = try tone(marker.stoppedAt + 0.25, marker.stoppedAt + 0.75)
        let latePeak = try XCTUnwrap(interval(marker.unmutedAt + 6, marker.unmutedAt + 7.5).map(abs).max())
        XCTAssertGreaterThan(before, 0.012)
        XCTAssertGreaterThan(after, 0.012)
        XCTAssertLessThanOrEqual(latePeak, 0.003)
        try addAudioE2EJSONAttachment(["beforeRunnerStop": before, "afterRunnerStop": after, "latePeak": latePeak],
                                    name: "timed-trial-runner-loss")
    }

    #endif

    @MainActor
    func verifyTimedTrial(_ pair: AudioE2EPair) async throws {
        let endpoint = pair.endpoint
        let model = endpoint.viewModel
        let call = model.currentCallReference
        XCTAssertTrue(model.isMuted)
        XCTAssertEqual(call.groupID, endpoint.run.groupID)
        XCTAssertEqual(model.availableCallRoutes, [endpoint.run.soleRoute])
        XCTAssertEqual(model.authenticatedPeerIDs, [pair.peerID])
        let otherCall = CallReference(accountAccessID: call.accountAccessID,
                                      connectionGeneration: call.connectionGeneration, groupID: UUID())
        XCTAssertFalse(model.setCallMuted(false, for: otherCall))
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

#if os(iOS)
private struct TrialRunnerCutoff: Decodable {
    let unmutedAt: Double
    let stoppedAt: Double
}
#endif
