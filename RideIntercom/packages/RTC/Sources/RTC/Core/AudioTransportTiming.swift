#if DEBUG
import CryptoKit
import Foundation
import Synchronization

/// Process-local observations for the synthetic audio E2E. The packet key is
/// only used to join observations inside the test and is never an attachment.
@_spi(Validation)
public enum AudioTransportTiming {
    public enum Stage: Equatable, Sendable {
        case dequeued, relaySend, dataChannelSend, dataChannelReceive, relayReceive
    }

    public struct Sample: Sendable {
        public let stage: Stage
        public let uptime: TimeInterval
        public let capture: TimeInterval?
        public let packetKey: SHA256.Digest?
    }

    private static let observer = Mutex<(@Sendable (Sample) -> Void)?>(nil)

    public static func observe(_ receive: (@Sendable (Sample) -> Void)?) {
        observer.withLock { $0 = receive }
    }

    public static func record(
        _ stage: Stage, capture: TimeInterval? = nil, envelope: Data? = nil,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard let receive = observer.withLock({ $0 }) else { return }
        let packetKey = envelope.map { SHA256.hash(data: $0) }
        receive(Sample(stage: stage, uptime: uptime, capture: capture, packetKey: packetKey))
    }
}
#endif
