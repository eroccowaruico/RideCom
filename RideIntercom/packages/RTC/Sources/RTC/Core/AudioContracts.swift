import Foundation

public struct RTCAudioCodecIdentifier: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral,
    CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.rawValue = try container.decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    public static let pcm16 = RTCAudioCodecIdentifier(rawValue: "pcm16")
    public static let opus = RTCAudioCodecIdentifier(rawValue: "opus")
    public static let mpeg4AACELD = RTCAudioCodecIdentifier(rawValue: "mpeg4AACELD")
    public static let mpeg4AACELDv2 = RTCAudioCodecIdentifier(rawValue: "mpeg4AACELDv2")
}

public struct RTCAudioFormat: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey { case sampleRate = "r", channelCount = "c" }
    public var sampleRate: Double
    public var channelCount: Int

    public init(sampleRate: Double = 48_000, channelCount: Int = 1) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
    }
}

/// Local media admission, independent of transport and group-key forwarding.
/// Membership IDs come from this CallSession's current membersChanged event.
public enum RTCAudioPeerPolicy: Codable, Equatable, Sendable {
    case groupMembers
    case admittedMemberships([PeerID: UUID])
}

public struct RTCAudioPolicy: Codable, Equatable, Sendable {
    public var preferredSendFormat: RTCAudioFormat
    public var preferredCodecs: [RTCAudioCodecIdentifier]
    public var maximumBitRate: Int?
    public var peerPolicy: RTCAudioPeerPolicy

    public init(
        preferredSendFormat: RTCAudioFormat = RTCAudioFormat(),
        preferredCodecs: [RTCAudioCodecIdentifier] = [.pcm16],
        maximumBitRate: Int? = nil,
        peerPolicy: RTCAudioPeerPolicy = .groupMembers
    ) {
        self.preferredSendFormat = preferredSendFormat
        self.preferredCodecs = preferredCodecs.isEmpty ? [.pcm16] : preferredCodecs
        self.maximumBitRate = maximumBitRate.map { max(0, $0) }
        self.peerPolicy = peerPolicy
    }
}

public struct RTCAudioPacket: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case sequenceNumber = "s", codec = "c", format = "f", capturedAt = "t"
        case sampleCount = "n", bitRate = "b", payload = "p"
        case captureToSendQueueTenths = "a"
    }
    public var sequenceNumber: UInt64
    public var codec: RTCAudioCodecIdentifier
    public var format: RTCAudioFormat
    public var capturedAt: TimeInterval
    public var sampleCount: Int?
    public var bitRate: Int?
    public var payload: Data
    private var captureToSendQueueTenths: Int?

    /// Elapsed time on the sender's own clock, in seconds. The optional wire
    /// value has 0.1 ms precision and is useful only within the live window.
    public var captureToSendQueue: TimeInterval? {
        get {
            guard let tenths = captureToSendQueueTenths, (0...1_200).contains(tenths) else { return nil }
            return Double(tenths) / 10_000
        }
        set {
            captureToSendQueueTenths = newValue.flatMap { duration in
                (0...0.12).contains(duration) ? Int((duration * 10_000).rounded()) : nil
            }
        }
    }

    public init(
        sequenceNumber: UInt64,
        codec: RTCAudioCodecIdentifier,
        format: RTCAudioFormat = RTCAudioFormat(),
        capturedAt: TimeInterval = Date().timeIntervalSince1970,
        sampleCount: Int? = nil,
        bitRate: Int? = nil,
        payload: Data
    ) {
        self.sequenceNumber = sequenceNumber
        self.codec = codec
        self.format = format
        self.capturedAt = capturedAt
        self.sampleCount = sampleCount.map { max(0, $0) }
        self.bitRate = bitRate.map { max(0, $0) }
        self.payload = payload
    }
}

public struct ReceivedAudioPacket: Equatable, Sendable {
    public var peerID: PeerID
    public var packet: RTCAudioPacket
    /// Transport that carried this packet into this device. Absent if the caller has no observation.
    public let receivedOn: RouteKind?

    public init(peerID: PeerID, packet: RTCAudioPacket, receivedOn: RouteKind? = nil) {
        self.peerID = peerID
        self.packet = packet
        self.receivedOn = receivedOn
    }
}
