import AudioCore
import Codec
import Foundation
import RTC
import Synchronization
import Testing

@testable import RideIntercom

extension AppTests.AudioPipelineTests {
    @Test func aacKeepsTheFirstReplyAcrossNativeCaptureBoundaries() throws {
        // Fifteen 512-sample callbacks cover all offsets against 480-sample AAC packets.
        for silentCallbacks in [0, 24, 55] {
            let boundaries = try (0..<15).map { try measureAACReply(phase: $0, silentCallbacks: silentCallbacks) }
            let waits = boundaries.map(\.wait)
            let gaps = boundaries.map(\.gap)
            print("AAC reply capture wait: silentCallbacks=\(silentCallbacks), samples=\(waits), packetGaps=\(gaps)")
            #expect(waits.allSatisfy { (0..<512).contains($0) },
                    "An available first packet must not wait another native input callback")
        }
    }

    private func measureAACReply(phase: Int, silentCallbacks: Int) throws -> (wait: Int, gap: Int) {
        let nativeFrames = 512
        let rate = 48_000.0
        let replyCallback = 80 + phase
        let onset = replyCallback * nativeFrames
        let transmitter = AppAudioTransmitter()
        let configuration = AppAudioPipelineConfiguration(
            preferredCodec: .mpeg4AACELD, transmitSoundIsolationEnabled: false)
        try transmitter.rebuild(
            configuration: configuration, encoding: configuration.codecRuntimeReport.activeConfiguration)
        defer { transmitter.stop() }
        let output = Mutex((inputEnd: 0, packets: [(RTCAudioPacket, Int)]()))
        transmitter.onPacket = { packet in output.withLock { $0.packets.append((packet, $0.inputEnd)) } }
        let voice = (0..<nativeFrames).map { Float(0.2 * sin(2 * .pi * Double($0) / 128)) }
        let processingDelay = Int((transmitter.processingLatency * rate).rounded())
        let firstVoiceSample = onset + processingDelay + (try #require(voice.firstIndex { $0 != 0 }))
        let silence = Array(repeating: Float(0), count: nativeFrames)
        for index in 0..<(replyCallback + 12) {
            let speaking = (8..<replyCallback - silentCallbacks).contains(index)
                || (replyCallback..<replyCallback + 6).contains(index)
            output.withLock { $0.inputEnd = (index + 1) * nativeFrames }
            transmitter.processMicrophone(.init(sequenceNumber: UInt64(index), format: .intercomMixer,
                capturedAt: Double(index * nativeFrames) / rate, samples: speaking ? voice : silence))
        }
        let packets = output.withLock { $0.packets }
        #expect(transmitter.failureCount == 0)
        let decoder = StreamingCodecDecoder()
        var precedingEnd: Int?
        var firstReply: (wait: Int, gap: Int)?
        var replyEnergy: Float = 0
        for (packet, inputEnd) in packets {
            #expect(packet.codec == .mpeg4AACELD)
            let start = Int((packet.capturedAt * rate).rounded())
            let count = try #require(packet.sampleCount)
            let decoded = try AppAudioCodecBridge.decode(packet, using: decoder)
            #expect(decoded.frameCount == count)
            if start + count <= firstVoiceSample {
                precedingEnd = start + count
            } else if start < firstVoiceSample + nativeFrames * 4 {
                if firstReply == nil {
                    #expect(start <= firstVoiceSample, "Send the packet containing the reply after native processing")
                    #expect(count == 480)
                    firstReply = (inputEnd - start - count, start - (try #require(precedingEnd)))
                }
                replyEnergy = max(replyEnergy, decoded.samples.lazy.map(abs).max() ?? 0)
            }
        }
        #expect(replyEnergy > 0.05, "A short reply must reach the native decoder as audible PCM")
        return try #require(firstReply, "The AAC stream must contain the first reply packet")
    }
}
