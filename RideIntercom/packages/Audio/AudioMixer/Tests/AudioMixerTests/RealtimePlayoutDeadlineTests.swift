import AudioCore
@preconcurrency import AVFAudio
import XCTest
@testable import AudioMixer

final class RealtimePlayoutDeadlineTests: XCTestCase {
    func testSameStreamRendersAdjacentPacketsBeforeAndAfterTheNativeDeadline() async throws {
        let probe = try PlaybackProbe(busID: "playout-deadline", sourceID: "voice")
        try probe.mixer.start(); probe.source.start()
        defer { probe.mixer.stop() }
        try await Task.sleep(for: .milliseconds(100))

        let packets = [Float(0.2), 0.3, 0.4].map { Array(repeating: $0, count: 480) }
        var reservations: [MixerPlayoutReservation] = []
        func schedule(_ index: Int) throws {
            try probe.source.schedule(.init(sequenceNumber: UInt64(index),
                capturedAt: 100 + Double(index) * 0.01, samples: packets[index]),
                arrivedAt: 100.013 + Double(index) * 0.01) { reservations.append($0) }
        }
        try schedule(0); try schedule(1)
        let first = try XCTUnwrap(reservations.first)
        let onTime = try XCTUnwrap(reservations.last)
        XCTAssertEqual(onTime.startSample, first.startSample + AVAudioFramePosition(first.frameCount))
        XCTAssertEqual(probe.source.playoutAdjustmentCount, 0)

        let due = onTime.startSample + AVAudioFramePosition(onTime.frameCount)
        let player = probe.source.playerNode
        let deadline = ContinuousClock.now + .milliseconds(100)
        while let time = player.lastRenderTime,
              let played = player.playerTime(forNodeTime: time), played.sampleTime <= due,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try schedule(2)
        let late = try XCTUnwrap(reservations.last)
        XCTAssertGreaterThan(late.completedSample, due)
        XCTAssertEqual(probe.source.lastPlayoutAdjustment?.reason, .pastRenderPosition)
        XCTAssertEqual(probe.source.playbackResetCount, 0)

        try await Task.sleep(for: .milliseconds(120))
        let samples = probe.received.snapshot.flatMap(\.samples)
        let start = try XCTUnwrap(samples.firstIndex { $0 > 0.1 })
        let gap = Int(late.startSample - due)
        guard gap > 0 else { return XCTFail("A reservation past the native deadline must leave a gap") }
        let expected = packets[0] + packets[1] + Array(repeating: 0, count: gap) + packets[2]
        XCTAssertLessThanOrEqual(start + expected.count, samples.count)
        XCTAssertEqual(samples.filter { $0 > 0.1 }.count, 1_440)
        XCTAssertTrue(zip(samples.dropFirst(start).prefix(expected.count), expected)
            .allSatisfy { abs($0 - $1) < 0.00001 })
        print("Native deadline: elapsed=\(late.completedSample - due), gap=\(gap)")
    }
}
