import Foundation
import XCTest

/// Timestamps of the local input and the remote stimulus heard at the native render tap.
struct AudioLatencyObservation {
    let capture: Double?
    let render: Double?
    let recording: RenderedAudioProbe.Recording?

    static func renderTime(reference: [Float], recording: RenderedAudioProbe.TimedRecording) -> Double? {
        let audio = recording.audio
        guard audio.invalid == 0, audio.rate > 0, let blocks = recording.blocks else { return nil }
        let expected = RenderedAudioProbe.features(reference, rate: 48_000)
        let observed = RenderedAudioProbe.features(audio.samples, rate: audio.rate)
        let middle = expected.count / 2
        let candidates = observed.count - expected.count + 1
        guard middle > 0, candidates > 0 else { return nil }
        let opening = SpeechContinuity.spectralAlignmentScores(
            observed, output: Array(expected.prefix(middle)), candidates: candidates)
        let closing = SpeechContinuity.spectralAlignmentScores(
            Array(observed.dropFirst(middle)), output: Array(expected.dropFirst(middle)), candidates: candidates)
        // The same utterance spans adjacent correlation bins. Separate the
        // peaks before refining the unique match against the energy envelope.
        let scores = zip(opening, closing).map { min($0, $1) }
        let peaks = scores.indices.filter { index in
            scores[index] >= 0.65
                && (index == 0 || scores[index] >= scores[index - 1])
                && (index + 1 == scores.count || scores[index] > scores[index + 1])
        }
        guard let best = peaks.first, peaks.count == 1 else { return nil }
        let limit = Int((Double(audio.samples.count) / audio.rate - Double(reference.count) / 48_000) * 1000)
        guard limit >= best * 10 else { return nil }
        let offset = SpeechContinuity.refineOffset(
            max(0, best * 10 - 10)...min(limit, best * 10 + 10), reference: audio.samples,
            referenceRate: audio.rate, output: reference, outputRate: 48_000)
        let sample = Int((Double(offset) * audio.rate / 1000).rounded())
        guard SpeechContinuity.containsCompleteUtterance(
            reference: reference, output: audio.samples, outputRate: audio.rate, firstOutputSample: sample
        ) else { return nil }
        guard let block = blocks.first(where: { ($0.startSample..<($0.startSample + $0.frameCount)).contains(sample) })
        else { return nil }
        return block.hostTime + Double(sample - block.startSample) / audio.rate
    }

    static func stimulus(source: [Float], scenarioIndex: Int) throws -> [Float] {
        let chunk = 24_000
        // Six half-second speech fragments yield 720 distinct orders. Each
        // scenario uses its own order so a late preceding probe cannot match.
        guard source.count >= 6 * chunk, (0..<720).contains(scenarioIndex) else {
            throw NSError(domain: "AudioE2E.LatencyFixture", code: 1)
        }
        var rank = scenarioIndex
        var remaining = Array(0..<6)
        var result: [Float] = []
        while !remaining.isEmpty {
            let index = remaining.remove(at: rank % remaining.count)
            rank /= remaining.count + 1
            result.append(contentsOf: source[(index * chunk)..<((index + 1) * chunk)])
        }
        return result
    }
}

extension AudioE2ETests {
    @MainActor
    func measureDuplexLatency(index: Int, scenario: AudioE2EScenario, pair: AudioE2EPair) async throws
        -> AudioLatencyObservation {
        let endpoint = pair.endpoint
        let isSenderA = endpoint.run.role == "a"
        let fixtures = endpoint.run.speechPair == "conversation"
            ? ("speech-ja", "reply-ja") : ("conversation-ja", "conversation-reply-ja")
        let local = try SpeechFileInput(name: isSenderA ? fixtures.0 : fixtures.1).samples
        let remote = try SpeechFileInput(name: isSenderA ? fixtures.1 : fixtures.0).samples
        var stimulus = try AudioLatencyObservation.stimulus(source: local, scenarioIndex: index)
        let reference = try AudioLatencyObservation.stimulus(source: remote, scenarioIndex: index)
        if isSenderA, let noise = endpoint.run.isolationNoise {
            stimulus = zip(stimulus, noise.samples(count: stimulus.count)).map(+)
        }
        let audio = endpoint.audio
        audio.probe.reset(recordsRenderClock: true)
        try await pair.barrier.meet("latency-" + scenario.id)
        audio.input.startLatencyFixture(stimulus)
        try await Task.sleep(for: .seconds(5))
        let recording = audio.probe.finishTimedRecording()
        let capture = audio.input.finishLatencyFixture()
        let render = await Task.detached {
            AudioLatencyObservation.renderTime(reference: reference, recording: recording)
        }.value
        return AudioLatencyObservation(capture: capture, render: render, recording: recording.audio)
    }
}

extension AudioE2ETests {
    func testOneShotLatencyRejectsAmbiguousAndIncompleteSpeech() throws {
        let samples = try SpeechFileInput(name: "conversation-ja").samples
        let reference = try AudioLatencyObservation.stimulus(source: samples, scenarioIndex: 0)
        let other = try AudioLatencyObservation.stimulus(source: samples, scenarioIndex: 1)
        let gap = [Float](repeating: 0, count: 4_800)
        let tenSeconds = [Float](repeating: 0, count: 480_000)

        func renderTime(_ output: [Float], reference: [Float]) -> Double? {
            AudioLatencyObservation.renderTime(reference: reference, recording: .init(
                audio: .init(samples: output, rate: 48_000, invalid: 0),
                blocks: [.init(startSample: 0, frameCount: output.count, hostTime: 100)], firstHostTime: 100))
        }

        let normal = try XCTUnwrap(renderTime(gap + reference + gap, reference: reference))
        XCTAssertEqual(normal, 100.1, accuracy: 0.001)
        let late = try XCTUnwrap(renderTime(tenSeconds + gap + reference + gap, reference: reference))
        XCTAssertEqual(late, 110.1, accuracy: 0.001)
        XCTAssertNil(renderTime(gap + reference + gap + reference + gap, reference: reference))
        XCTAssertNil(renderTime(gap + other + gap, reference: reference))
        var missing = reference
        missing.replaceSubrange(72_000..<120_000, with: repeatElement(0, count: 48_000))
        XCTAssertNil(renderTime(gap + missing + gap, reference: reference))
    }
}
