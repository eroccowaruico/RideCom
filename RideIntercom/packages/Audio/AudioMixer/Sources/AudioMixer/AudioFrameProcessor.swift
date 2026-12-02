import AudioCore
@preconcurrency import AVFAudio
import Foundation

/// A serial, caller-driven Audio Unit chain. Capture processing does not need
/// an output device, a playback reservation, or a second hardware render clock.
/// Effects retain their native history and reported algorithmic latency.
public final class AudioFrameProcessor {
    public let mixer: AudioMixer
    public let bus: MixerBus
    private let input = ManualFrameInput()
    private let output: AVAudioPCMBuffer
    private var sequence: UInt64 = 0
    private let normalizer = MixerPCMStreamNormalizer()
    private let packetDuration: TimeInterval?
    private var isFinishing = false
    private let suspendsDuringSilence: Bool
    private var silentInputDuration: TimeInterval = 0
    private var silentOutputDuration: TimeInterval = 0
    private var inputEnd: TimeInterval?
    private var inputFormat: AudioFormat?

    public init(format: AudioFormat, outputFormat: AudioFormat, busID: String = "processor",
                packetDuration: TimeInterval? = 0.01,
                suspendsDuringSilence: Bool = false,
                onFrame: @escaping (PCMFrame, AudioProcessingReport) -> Void) throws {
        self.packetDuration = packetDuration
        self.suspendsDuringSilence = suspendsDuringSilence
        mixer = try AudioMixer(audioFormat: format)
        try mixer.engine.enableManualRenderingMode(.offline, format: mixer.format, maximumFrameCount: 4096)
        bus = try mixer.createBus(busID)
        let input = self.input
        let source = AVAudioSourceNode(format: mixer.format) { _, _, count, buffers in
            input.render(count: count, buffers: buffers)
        }
        try bus.addSource(source, id: "microphone-input")
        _ = try bus.installPCMSink(id: "processed-output", targetFormat: outputFormat,
            packetDuration: packetDuration, captureRenderedAudio: false, onFrame: onFrame)
        try mixer.routeToOutput(bus)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: mixer.format, frameCapacity: 4096) else {
            throw AudioMixerError.formatCreationFailed(format)
        }
        output = buffer
    }

    public func start() throws { try mixer.start() }
    public func stop() { mixer.stop() }
    deinit { mixer.stop() }

    /// Change only the wire format. The hardware clock, effects and partial
    /// input packet remain intact. Call on the same serial owner as process.
    public func updateOutputFormat(_ format: AudioFormat) throws {
        try bus.updatePCMSinkFormat(id: "processed-output", targetFormat: format)
    }

    public func process(_ frame: PCMFrame) throws {
        _ = try frame.validated()
        guard frame.frameCount > 0 else { return }
        if let inputEnd, inputFormat != frame.format || abs(frame.capturedAt - inputEnd) > 2 / frame.format.sampleRate {
            reset()
        }
        // Observed input advances even while exact digital silence sleeps.
        // Only absence/discontinuity, not suppressed rendering, starts a stream.
        inputEnd = frame.capturedAt + Double(frame.frameCount) / frame.format.sampleRate
        inputFormat = frame.format
        // Only exact digital silence can sleep. Drain declared native delay/tail
        // as well as 250 ms of zero output, so downstream codecs can flush their
        // partial packets. An audible first sample resumes in this same call.
        let silent = !isFinishing && suspendsDuringSilence && frame.samples.allSatisfy { $0 == 0 }
        if silent {
            let drained = max(0.25, bus.processingLatency + bus.processingTailTime)
            if silentInputDuration >= drained && silentOutputDuration >= 0.25 { return }
            silentInputDuration += Double(frame.frameCount) / frame.format.sampleRate
        } else { silentInputDuration = 0; silentOutputDuration = 0 }
        let normalized = try normalizer.normalize(frame, to: mixer.audioFormat, operation: .normalizeSource).frame
        guard normalized.frameCount > 0 else { return }
        input.buffer = try normalized.makePCMBuffer()
        input.offset = 0
        defer { input.buffer = nil }
        var offset = 0
        while offset < normalized.frameCount {
            let count = AVAudioFrameCount(min(Int(output.frameCapacity), normalized.frameCount - offset))
            guard try mixer.engine.renderOffline(count, to: output) == .success, output.frameLength == count else {
                throw AudioMixerError.pcmSourceScheduleFailed(
                    "Audio Unit chain did not render the complete input quantum")
            }
            guard let processed = PCMFrame(buffer: output, sequenceNumber: sequence,
                capturedAt: normalized.capturedAt + Double(offset) / mixer.audioFormat.sampleRate) else {
                throw AudioMixerError.pcmSourceScheduleFailed("Invalid rendered PCM format")
            }
            sequence &+= 1
            try bus.deliverToSinks(processed)
            if silent && processed.samples.allSatisfy({ $0 == 0 }) {
                silentOutputDuration += Double(count) / mixer.audioFormat.sampleRate
            } else { silentOutputDuration = 0 }
            offset += Int(count)
        }
    }

    /// Drain the active native chain into the existing sink on its render clock.
    /// The caller compensates `bus.processingLatency` when selecting the input
    /// timeline. A second finish is a no-op; later input starts a fresh stream.
    public func finish() throws {
        guard let end = inputEnd, let format = inputFormat else { return }
        let duration = bus.processingLatency + bus.processingTailTime + (packetDuration ?? 0)
        // Reject unsupported unbounded effects instead of silently losing tail.
        guard duration.isFinite, duration >= 0, duration <= 10 else {
            throw AudioMixerError.pcmSourceScheduleFailed("Effect drain duration exceeds the 10 second limit")
        }
        let total = Int((duration * format.sampleRate).rounded(.up))
        isFinishing = true
        defer {
            isFinishing = false
            reset()
        }
        var offset = 0
        while offset < total {
            let count = min(4096, total - offset)
            try process(.init(sequenceNumber: sequence, format: format,
                capturedAt: end + Double(offset) / format.sampleRate,
                samples: Array(repeating: 0, count: count * format.channelCount)))
            offset += count
        }
    }

    /// Discard buffered samples and effect history without rebuilding the graph.
    public func reset() {
        bus.resetProcessingState()
        normalizer.reset()
        inputEnd = nil
        inputFormat = nil
        silentInputDuration = 0
        silentOutputDuration = 0
    }
}

/// Used exclusively inside synchronous offline rendering on the processor's
/// serial owner. AVAudioPlayerNode's asynchronous schedule queue is unsuitable
/// here: rendering immediately after scheduling can insert an empty quantum.
private final class ManualFrameInput: @unchecked Sendable {
    var buffer: AVAudioPCMBuffer?
    var offset = 0
    func render(count: AVAudioFrameCount, buffers: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        guard let buffer, let channels = buffer.floatChannelData,
              offset + Int(count) <= Int(buffer.frameLength) else { return kAudio_ParamError }
        for (channel, destination) in UnsafeMutableAudioBufferListPointer(buffers).enumerated() {
            guard let data = destination.mData, channel < Int(buffer.format.channelCount) else {
                return kAudio_ParamError
            }
            data.copyMemory(
                from: channels[channel].advanced(by: offset), byteCount: Int(count) * MemoryLayout<Float>.size)
        }
        offset += Int(count)
        return noErr
    }
}
