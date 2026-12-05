import AVFAudio
import AudioCore
import Foundation
import SessionManager
import RTC
import XCTest
@testable import RideIntercom

enum IsolationNoiseFixture: String {
    case tones = "1"
    case broadband

    func samples(count: Int) -> [Float] {
        switch self {
        case .tones:
            return (0..<count).map { index in
                let time = Double(index) / 48_000
                return Float(0.030 * sin(2 * .pi * 397 * time) + 0.020 * sin(2 * .pi * 1763 * time))
            }
        case .broadband:
            var seed: UInt32 = 1
            var low: Float = 0
            let noise: [Float] = (0..<count).map { _ in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let white = Float(seed >> 8) / 8_388_608 - 1
                low += 0.1 * (white - low)
                return low + 0.18 * white
            }
            let energy = noise.reduce(0.0) { $0 + Double($1) * Double($1) }
            guard energy > 0 else { return noise }
            // Match the long-window RMS of the existing two tones.
            let scale = Float(sqrt(0.00065 * Double(count) / energy))
            return noise.map { $0 * scale }
        }
    }
}

@MainActor
final class FixtureKeychain: KeychainSecretStoring {
    private var values: [String: [String: String]] = [:]
    func createSecretIfAbsent(_ value: String, service: String, account: String) -> String {
        if let retained = values[service]?[account] { return retained }
        values[service, default: [:]][account] = value
        return value
    }
    func accounts(service: String) -> [String] { Array(values[service, default: [:]].keys) }
    func saveSecret(_ secret: String, service: String, account: String) {
        values[service, default: [:]][account] = secret
    }
    func secret(service: String, account: String) -> String? { values[service]?[account] }
    func deleteSecret(service: String, account: String) { values[service]?[account] = nil }
}

/// Legacy scenarios coordinate over the same authenticated, encrypted connection.
/// Long outage scenarios can coordinate through their independent fixture worker.
@MainActor
final class AudioE2EBarrier {
    private var received: Set<String> = []
    private let session: any RideIntercom.CallSession
    private let rendezvous: (@MainActor (String, Double) async throws -> Void)?

    init(session: any RideIntercom.CallSession, rendezvous: (@MainActor (String, Double) async throws -> Void)? = nil) {
        self.session = session
        self.rendezvous = rendezvous
        guard rendezvous == nil else { return }
        let original = session.onEvent
        session.onEvent = { [weak self] event in
            original?(event)
            if case .receivedApplicationData(_, let message) = event,
               message.namespace == "test.audio-e2e", let token = String(data: message.payload, encoding: .utf8) {
                self?.received.insert(token)
            }
        }
    }

    func meet(_ phase: String, timeout: Double = 30) async throws {
        if let rendezvous { try await rendezvous(phase, timeout); return }
        for suffix in ["ready", "ack"] {
            let token = phase + ":" + suffix
            let start = ContinuousClock.now
            repeat {
                session.sendApplicationData(.init(namespace: "test.audio-e2e", payload: Data(token.utf8)))
                try await Task.sleep(for: .milliseconds(100))
                if start.duration(to: .now) > .seconds(timeout) {
                    throw NSError(domain: "AudioE2E.Barrier.\(token)", code: 1)
                }
            } while !received.contains(token)
        }
    }

    /// Deliver a small value through the same group control path as the rendezvous.
    func exchange(_ phase: String, value: String) async throws -> String {
        let prefix = phase + ":value:"
        let ack = phase + ":received"
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        repeat {
            session.sendApplicationData(.init(namespace: "test.audio-e2e", payload: Data((prefix + value).utf8)))
            let remote = received.first { $0.hasPrefix(prefix) }
            if remote != nil {
                session.sendApplicationData(.init(namespace: "test.audio-e2e", payload: Data(ack.utf8)))
            }
            try await Task.sleep(for: .milliseconds(100))
            if let remote, received.contains(ack) { return String(remote.dropFirst(prefix.count)) }
        } while ContinuousClock.now < deadline
        throw NSError(domain: "AudioE2E.Barrier." + phase, code: 1)
    }
}

/// Fixture position follows capture time. A missing native interval omits the
/// corresponding source samples; it must not delay all later fixture speech.
struct CaptureTimedFixture {
    let samples: [Float]
    private var origin: Double?
    let repeats: Bool
    init(samples: [Float], repeats: Bool = true) {
        self.samples = samples
        self.repeats = repeats
    }
    mutating func render(capturedAt: Double, format: AudioFormat, frameCount: Int, restart: Bool = false) -> [Float] {
        if restart { origin = capturedAt }
        let start = origin ?? capturedAt
        origin = start
        var beginning = (capturedAt - start) * 48000
        if abs(beginning - beginning.rounded()) < 0.0001 { beginning = beginning.rounded() }
        let step = 48000 / format.sampleRate
        var block: [Float] = []
        block.reserveCapacity(frameCount * format.channelCount)
        for frame in 0..<frameCount {
            var position = beginning + Double(frame) * step
            if repeats {
                position = position.truncatingRemainder(dividingBy: Double(samples.count))
                if position < 0 { position += Double(samples.count) }
            }
            guard position >= 0, position < Double(samples.count) else {
                block.append(contentsOf: repeatElement(0, count: format.channelCount))
                continue
            }
            let index = Int(position), fraction = Float(position - Double(Int(position)))
            let next = index + 1 < samples.count ? samples[index + 1] : (repeats ? samples[0] : 0)
            let value = samples[index] * (1 - fraction) + next * fraction
            block.append(contentsOf: repeatElement(value, count: format.channelCount))
        }
        return block
    }
}

/// Test-only microphone boundary. Everything downstream uses the shipping path.
final class SpeechFileInput: AudioInputStreamBackend {
    private enum FrameDelivery { case speech, restartSpeech, silence, disabled, latency }

    struct DeliveryTiming: Encodable {
        let capture: Double
        let duration: Double
        let callback: Double
        let handedOff: Double
        let returned: Double
    }

    let samples: [Float]
    private let timingLock = NSLock()
    private var frameDelivery = FrameDelivery.speech
    private var latencyFixture: CaptureTimedFixture?
    private var latencyOrigin: Double?
    private var firstCapture: Double?
    private var inputDelivery: (startedAt: Double, frames: [DeliveryTiming])?
    private var captureAges: [Double] = []
    private var captureDurations: [Double] = []
    private var previousCaptureEnd: Double?
    private var clockDiscontinuities: [[String: Double]] = []
    var captureDiscontinuities: [[String: Double]] { timingLock.withLock { clockDiscontinuities } }
    private var processingUpdates: [[String: Double]] = []
    var voiceProcessingTimings: [[String: Double]] { timingLock.withLock { processingUpdates } }
    var captureTiming: [String: Double] { timingLock.withLock {
            [
                "maximumCallbackAge": captureAges.max() ?? 0,
                "meanCallbackAge": captureAges.reduce(0, +) / Double(max(1, captureAges.count)),
         "minimumCompletedSampleAge": zip(captureAges, captureDurations).map { $0 - $1 }.min() ?? 0,
         "maximumFrameDuration": captureDurations.max() ?? 0, "minimumFrameDuration": captureDurations.min() ?? 0]
    } }
    var firstCaptureTime: Double? { timingLock.withLock { firstCapture } }
    var droppedCaptureFrameCount: Int {
        #if os(iOS)
        hardware.droppedCaptureFrameCount
        #else
        0
        #endif
    }
    func setFrameDeliveryEnabled(_ enabled: Bool) {
        timingLock.withLock { frameDelivery = enabled ? .speech : .disabled }
    }

    func setSilentInput(_ silent: Bool) {
        timingLock.withLock { frameDelivery = silent ? .silence : .speech }
    }

    func restartSpeech() {
        timingLock.withLock { frameDelivery = .restartSpeech }
    }

    func startLatencyFixture(_ samples: [Float]) {
        timingLock.withLock {
            latencyFixture = CaptureTimedFixture(samples: samples, repeats: false)
            latencyOrigin = nil
            frameDelivery = .latency
        }
    }

    func finishLatencyFixture() -> Double? {
        timingLock.withLock {
            frameDelivery = .speech
            latencyFixture = nil
            return latencyOrigin
        }
    }

    private func latencyBlock(capturedAt: Double, format: AudioFormat, frameCount: Int) -> [Float] {
        timingLock.withLock {
            if latencyOrigin == nil, latencyFixture != nil { latencyOrigin = capturedAt }
            return latencyFixture?.render(capturedAt: capturedAt, format: format, frameCount: frameCount)
                ?? Array(repeating: 0, count: frameCount * format.channelCount)
        }
    }

    func observeInputDelivery() {
        timingLock.withLock { inputDelivery = (ProcessInfo.processInfo.systemUptime, []) }
    }

    func finishInputDelivery() -> [DeliveryTiming]? {
        timingLock.withLock {
            defer { inputDelivery = nil }
            return inputDelivery?.frames
        }
    }

    private func recordCaptureTime(_ time: Double, duration: Double) -> (FrameDelivery, Double?) { timingLock.withLock {
        if firstCapture == nil { firstCapture = time }
        let host = ProcessInfo.processInfo.systemUptime
        if let previousCaptureEnd, abs(time - previousCaptureEnd) > 2 / 48000.0 {
            clockDiscontinuities.append(["host": host, "capture": time, "gap": time - previousCaptureEnd])
        }
        previousCaptureEnd = time + duration
        captureAges.append(host - time); captureDurations.append(duration)
        let delivery = frameDelivery
        if delivery == .restartSpeech {
            inputDelivery = (host, [])
            frameDelivery = .speech
        }
        return (delivery, inputDelivery == nil ? nil : host)
    } }

    private func deliver(_ frame: PCMFrame, callback: Double?, onFrame: (PCMFrame) -> Void) {
        guard let callback else { onFrame(frame); return }
        let handedOff = ProcessInfo.processInfo.systemUptime
        onFrame(frame)
        let returned = ProcessInfo.processInfo.systemUptime
        let duration = Double(frame.frameCount) / frame.format.sampleRate
        timingLock.withLock {
            // A callback that started in the previous window can return after the next one opens.
            guard let startedAt = inputDelivery?.startedAt, callback >= startedAt else { return }
            inputDelivery?.frames.append(.init(capture: frame.capturedAt, duration: duration, callback: callback,
                                               handedOff: handedOff, returned: returned))
        }
    }
    #if os(iOS)
    private let hardware: SystemAudioInputStreamBackend
    #endif
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "audio-e2e.fixture", qos: .userInteractive)

    init(samples: [Float], engine: AVAudioEngine = AVAudioEngine()) {
        self.samples = samples
        #if os(iOS)
        hardware = SystemAudioInputStreamBackend(engine: engine)
        #endif
    }

    init(name: String, engine: AVAudioEngine = AVAudioEngine(), isolationNoise: IsolationNoiseFixture? = nil) throws {
        #if os(iOS)
        hardware = SystemAudioInputStreamBackend(engine: engine)
        #endif
        let url = try XCTUnwrap(Bundle(for: AudioE2ETests.self).url(forResource: name, withExtension: "wav"))
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        )
        try file.read(into: buffer)
        precondition(file.processingFormat.sampleRate == 48_000 && file.processingFormat.channelCount == 1)
        let channel = try XCTUnwrap(buffer.floatChannelData)[0]
        let input = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        if let isolationNoise {
            // Keep the other endpoint and the speech match references clean.
            samples = zip(input, isolationNoise.samples(count: input.count)).map(+)
        } else {
            samples = Array(input)
        }
    }

    func updateVoiceProcessing(_ configuration: AudioInputVoiceProcessingConfiguration) throws {
        #if os(iOS)
        let start = ProcessInfo.processInfo.systemUptime
        defer { timingLock.withLock { processingUpdates.append(["host": start,
            "duration": ProcessInfo.processInfo.systemUptime - start]) } }
        try hardware.updateVoiceProcessing(configuration)
        #else
        // No hardware voice processing at the file boundary; never report it applied.
        throw AudioStreamError.unsupportedOnCurrentPlatform
        #endif
    }

    private func renderBlock(
        _ delivery: FrameDelivery, fixture: inout CaptureTimedFixture, capturedAt: Double, format: AudioFormat,
        frameCount: Int
    ) -> [Float]? {
        switch delivery {
        case .disabled:
            return nil
        case .silence:
            return Array(repeating: 0, count: frameCount * format.channelCount)
        case .latency:
            return latencyBlock(capturedAt: capturedAt, format: format, frameCount: frameCount)
        case .speech, .restartSpeech:
            return fixture.render(capturedAt: capturedAt, format: format, frameCount: frameCount,
                                  restart: delivery == .restartSpeech)
        }
    }

    func startCapture(
        configuration: AudioInputStreamConfiguration, onFrame: @escaping (PCMFrame) -> Void
    ) throws -> AudioFormat {
        try stopCapture()
        timingLock.withLock { firstCapture = nil; previousCaptureEnd = nil }
        #if os(iOS)
        var fixture = CaptureTimedFixture(samples: samples)
        // Exercise the real iOS input engine, route format and capture clock.
        // Discard microphone values immediately; only fixture samples leave here.
        return try hardware.startCapture(configuration: configuration) { [weak self] frame in
            guard let self else { return }
            let (delivery, callback) = recordCaptureTime(frame.capturedAt,
                duration: Double(frame.frameCount) / frame.format.sampleRate)
            guard let block = renderBlock(delivery, fixture: &fixture, capturedAt: frame.capturedAt,
                                          format: frame.format, frameCount: frame.frameCount) else { return }
            deliver(PCMFrame(sequenceNumber: frame.sequenceNumber, format: frame.format,
                             capturedAt: frame.capturedAt, samples: block), callback: callback, onFrame: onFrame)
        }
        #else
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        var fixture = CaptureTimedFixture(samples: samples)
        var sequence: UInt64 = 0
        let captureEpoch = ProcessInfo.processInfo.systemUptime
        timer.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10), leeway: .nanoseconds(0))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // Dispatch may coalesce wakeups. Deliver every completed interval,
            // as the real capture ring does, without slowing the fixture clock.
            let ticks = max(1, self.timer?.data ?? 1)
            for _ in 0..<ticks {
                let captureTime = captureEpoch + Double(sequence) * 0.01
                defer { sequence += 1 }
                let (delivery, callback) = recordCaptureTime(captureTime, duration: 0.01)
                guard let block = renderBlock(delivery, fixture: &fixture, capturedAt: captureTime,
                                              format: .init(), frameCount: 480) else { continue }
                deliver(PCMFrame(sequenceNumber: sequence, format: .init(), capturedAt: captureTime, samples: block),
                        callback: callback, onFrame: onFrame)
            }
        }
        self.timer = timer
        timer.resume()
        return AudioFormat(sampleRate: 48_000, channelCount: 1)
        #endif
    }

    func stopCapture() throws {
        timer?.cancel(); timer = nil
        #if os(iOS)
        try hardware.stopCapture()
        #endif
    }
    deinit { timer?.cancel() }
}

extension AudioE2ETests {
    func testFixturePreservesClockGapsWithoutDelayingLaterSpeech() {
        var fixture = CaptureTimedFixture(samples: (0..<48000).map(Float.init))
        XCTAssertEqual(fixture.render(capturedAt: 100, format: .init(), frameCount: 480), (0..<480).map(Float.init))
        XCTAssertEqual(
            fixture.render(capturedAt: 100.02, format: .init(), frameCount: 480), (960..<1440).map(Float.init),
            "A missing 10 ms interval must omit exactly those samples, not shift the rest of the utterance"
        )
        XCTAssertEqual(
            fixture.render(capturedAt: 100.03, format: .init(), frameCount: 480), (1440..<1920).map(Float.init)
        )
        XCTAssertEqual(
            fixture.render(capturedAt: 160, format: .init(), frameCount: 480, restart: true),
            (0..<480).map(Float.init)
        )
        XCTAssertEqual(
            fixture.render(capturedAt: 160.02, format: .init(), frameCount: 480), (960..<1440).map(Float.init)
        )
    }
}
