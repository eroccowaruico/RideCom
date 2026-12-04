import AVFAudio
import AudioCore
import AudioToolbox
import Foundation
import RTC
import Synchronization
import Testing
@testable import RideIntercom

extension AppTests {
    @MainActor
    struct ReceiveIsolationLatencyTests {
        @Test(arguments: [Float(50), 80])
        func receiveMixMeasuresTheNativeIsolationDelay(mixPercent: Float) throws {
            let bypass = try measure(mixPercent: nil)
            let active = try measure(mixPercent: mixPercent)
            let upstream = try #require(active.upstream)
            let isolated = try #require(active.isolated)
            let effectFrames = isolated - upstream
            let outputFrames = active.output - bypass.output
            print("Receive isolation \(mixPercent)%: reported=\(active.reported) frames, "
                  + "effect=\(effectFrames) frames, output increase=\(outputFrames) frames")
            #expect(active.reported > 0)
            #expect(abs(effectFrames - active.reported) <= 2)
            #expect(abs(outputFrames - effectFrames) <= 2)
        }

        private func measure(mixPercent: Float?) throws -> IsolationDelay {
            let engine = AVAudioEngine()
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 480)
            let receiver = AppAudioReceiver()
            try receiver.rebuild(engine: engine, configuration: .init(
                mixerFormat: .init(sampleRate: 48_000, channelCount: 1),
                outputHardwareFormat: .init(sampleRate: 48_000, channelCount: 1),
                transmitSoundIsolationEnabled: false,
                receiveMixSoundIsolationEnabled: mixPercent != nil,
                receiveMaximumBufferedDuration: 0.12, receivePlayoutDelay: 0.002
            ), peers: ["peer"], rendersToHardware: true, startsClock: false, onOutput: { _ in })
            defer { receiver.stop() }
            let probe = try mixPercent.map { try IsolationBoundaryProbe(engine: engine, mixPercent: $0) }
            defer { probe?.removeTaps() }
            let marker = (0..<480).map { index in
                let position = Float(index)
                return 0.25 * sin(position * (0.07 + 0.0005 * position))
            }
            let frame = PCMFrame(sequenceNumber: 0, capturedAt: ProcessInfo.processInfo.systemUptime, samples: marker)
            _ = try receiver.receive(
                AppTestSupport.receivedAudioPacket(peerID: "peer", frame: frame, codec: .pcm16))
            try receiver.start()
            if let probe, let mixPercent {
                #expect(probe.mixPercent == mixPercent)
                #expect(probe.isActive)
            }
            var output: [Float] = []
            for _ in 0..<24 {
                try #require(engine.renderOffline(480, to: buffer) == .success)
                let channel = try #require(buffer.floatChannelData)[0]
                output.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            }
            return try IsolationDelay(
                upstream: probe?.upstream.withLock { try $0.match(marker) },
                isolated: probe?.isolated.withLock { try $0.match(marker) },
                output: markerPosition(marker, in: output), reported: probe?.reportedFrames ?? 0
            )
        }
    }
}

private struct IsolationDelay {
    let upstream: Int?
    let isolated: Int?
    let output: Int
    let reported: Int
}

private final class IsolationBoundaryProbe: Sendable {
    let upstream = Mutex(IsolationTapSamples())
    let isolated = Mutex(IsolationTapSamples())
    private let effect: AVAudioUnitEffect
    private let input: AVAudioNode
    private let inputBus: AVAudioNodeBus

    init(engine: AVAudioEngine, mixPercent: Float) throws {
        let activeEffects = engine.attachedNodes.compactMap { $0 as? AVAudioUnitEffect }.filter {
            !$0.bypass && $0.withAUAudioUnit {
                $0.componentDescription.componentSubType == kAudioUnitSubType_AUSoundIsolation
            }
        }
        try #require(activeEffects.count == 1)
        effect = activeEffects[0]
        let parameter = try #require(effect.withAUAudioUnit {
            $0.parameterTree?.parameter(withAddress: AUParameterAddress(kAUSoundIsolationParam_WetDryMixPercent))
        })
        parameter.value = mixPercent
        let connection = try #require(engine.inputConnectionPoint(for: effect, inputBus: 0))
        input = try #require(connection.node)
        inputBus = connection.bus
        try input.installAudioTap(onBus: inputBus, bufferSize: 480, format: nil) { [self] buffer, time in
            upstream.withLock { $0.append(buffer, at: time) }
        }
        do {
            try effect.installAudioTap(onBus: 0, bufferSize: 480, format: nil) { [self] buffer, time in
                isolated.withLock { $0.append(buffer, at: time) }
            }
        } catch {
            input.removeTap(onBus: inputBus)
            throw error
        }
    }

    var reportedFrames: Int { Int((effect.latency * 48_000).rounded()) }
    var isActive: Bool { !effect.bypass }
    var mixPercent: AUValue? {
        effect.withAUAudioUnit {
            $0.parameterTree?.parameter(withAddress: AUParameterAddress(kAUSoundIsolationParam_WetDryMixPercent))?.value
        }
    }

    func removeTaps() {
        input.removeTap(onBus: inputBus)
        effect.removeTap(onBus: 0)
    }
}

private struct IsolationTapSamples {
    var start: Int?
    var values: [Float] = []
    var contiguous = true

    mutating func append(_ buffer: AVReadOnlyAudioPCMBuffer, at time: AVAudioTime) {
        guard time.isSampleTimeValid, case .float(let channel) = buffer.channelData(0) else { return }
        let frame = Int(time.sampleTime)
        if let start {
            contiguous = contiguous && start + values.count == frame
        } else {
            start = frame
        }
        values.append(contentsOf: (0..<Int(buffer.frameLength)).map { channel[$0] })
    }

    func match(_ marker: [Float]) throws -> Int {
        try #require(contiguous)
        return try #require(start) + markerPosition(marker, in: values)
    }
}

private func markerPosition(_ marker: [Float], in recording: [Float]) throws -> Int {
    let firstSignal = try #require(recording.firstIndex { abs($0) > 0.001 })
    let lower = max(0, firstSignal - 256)
    let upper = min(recording.count - marker.count, firstSignal + 256)
    try #require(lower <= upper)
    let markerPower = marker.reduce(0) { $0 + $1 * $1 }
    var best: (position: Int, score: Float) = (lower, 0)
    for position in lower...upper {
        var dot: Float = 0
        var signalPower: Float = 0
        for index in marker.indices {
            let sample = recording[position + index]
            dot += marker[index] * sample
            signalPower += sample * sample
        }
        let score = signalPower > 0 ? dot / sqrt(markerPower * signalPower) : 0
        if score > best.score { best = (position, score) }
    }
    try #require(best.score > 0.8)
    return best.position
}
