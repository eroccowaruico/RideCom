import CryptoKit
import Foundation

enum RelayBody: Codable, Equatable, Sendable {
    case presence
    case leave
    case audio(RTCAudioPacket)
    case application(ApplicationDataMessage)
    var delivery: ApplicationDataDelivery {
        switch self {
        case .audio: .unreliable
        case .presence, .leave: .reliable
        case .application(let message): message.delivery
        }
    }
}

private struct GroupRelayEnvelope: Codable {
    private enum CodingKeys: String, CodingKey {
        case session = "s", origin = "o", epoch = "e", sequence = "q"
        case path = "p", body = "b", internetReady = "i"
    }
    var session: String
    var origin: PeerDescriptor
    var epoch: UUID
    var sequence: UInt64
    var path: [PeerID]
    var body: RelayBody
    var internetReady: Bool

    func withoutSendQueueAge() -> Self {
        guard case .audio(var packet) = body else { return self }
        var envelope = self
        packet.captureToSendQueue = nil
        envelope.body = .audio(packet)
        return envelope
    }
}

/// Group-key authenticated, bounded flooding. A gateway is any member with links
/// on both networks. No leader lease can strand members behind a failed gateway.
/// Every origin/epoch/sequence is forwarded at most once per device, with <= 8 hops.
struct GroupRelay: Sendable {
    static let namespace = "rtc.group-relay.v2"
    static let presenceLifetime: TimeInterval = 8
    struct Reception: Equatable {
        var peer: PeerDescriptor
        var body: RelayBody
        var forward: Data?
        var didRestart: Bool
        var path: [PeerID]
    }
    private struct Member: Sendable {
        var peer: PeerDescriptor
        var epoch: UUID
        var membershipID = UUID()
        var retired: [UUID] = []
        var highest: UInt64 = 0
        var seen = [UInt64?](repeating: nil, count: 1024)
        var presenceSequence: UInt64 = 0
        var lastActivity: TimeInterval
        var left = false
        var internetReady = false
        mutating func accept(_ sequence: UInt64) -> Bool {
            guard sequence >= highest || highest - sequence < 1024 else { return false }
            let index = Int(sequence % 1024)
            guard seen[index] != sequence else { return false }
            seen[index] = sequence; highest = max(highest, sequence)
            return true
        }

        mutating func acceptAudio(epoch: UUID, sequence: UInt64, now: TimeInterval) -> Bool {
            guard self.epoch == epoch, !left, now - lastActivity < GroupRelay.presenceLifetime,
                  accept(sequence) else { return false }
            // Fresh audio sustains an established membership while control reconnects.
            lastActivity = now
            return true
        }
    }
    private var request: CallStartRequest
    var internetReady = false
    private(set) var continuationDeadline: ContinuousClock.Instant?
    private let epoch = UUID()
    private var sequence: UInt64 = 0
    private var audioSequence: UInt64 = 0
    private var peers: [PeerID: Member] = [:]
    init(request: CallStartRequest) {
        self.request = request
        continuationDeadline = request.continuationDeadline
    }

    mutating func updateAudioPolicy(_ policy: RTCAudioPolicy) {
        request.audioPolicy = policy
    }

    mutating func make(_ body: RelayBody, now: TimeInterval) throws -> Data {
        var body = body
        if case .audio(var packet) = body {
            // An audio-only sequence survives capture restarts without making
            // presence/control traffic look like missing audio packets.
            packet.sequenceNumber = audioSequence
            audioSequence &+= 1
            body = .audio(packet)
        }
        sequence &+= 1
        let envelope = try encode(GroupRelayEnvelope(
            session: request.sessionID, origin: request.localPeer, epoch: epoch,
            sequence: sequence, path: [request.localPeer.id], body: body, internetReady: internetReady
        ))
        #if DEBUG
        if case .audio(let packet) = body {
            AudioTransportTiming.record(.relaySend, capture: packet.capturedAt, envelope: envelope)
        }
        #endif
        return envelope
    }

    mutating func receive(
        _ bytes: Data, from hop: PeerID, now: TimeInterval, preparesAudioForwarding: Bool = true
    ) -> Reception? {
        guard bytes.count <= 32768, var envelope = try? decode(bytes), envelope.session == request.sessionID,
              envelope.origin.id != request.localPeer.id, envelope.path.first == envelope.origin.id,
              envelope.path.last == hop, (1...8).contains(envelope.path.count),
              Set(envelope.path).count == envelope.path.count, !envelope.path.contains(request.localPeer.id),
              envelope.origin.id.isValidRelayID,
              envelope.origin.displayName.utf8.count <= 320 else { return nil }
        let didRestart: Bool
        if case .audio(let packet) = envelope.body {
            // Validate before updating the stored replay window in place.
            guard packet.payload.count <= 8192, request.audioPolicy.preferredCodecs.contains(packet.codec),
                  packet.format.sampleRate.isFinite, (8_000...48_000).contains(packet.format.sampleRate),
                  (1...2).contains(packet.format.channelCount),
                  peers[envelope.origin.id]?.acceptAudio(epoch: envelope.epoch, sequence: envelope.sequence, now: now)
                    == true else { return nil }
            didRestart = false
            #if DEBUG
            AudioTransportTiming.record(.relayReceive, capture: packet.capturedAt, envelope: bytes)
            #endif
        } else {
            guard let restarted = receiveControl(envelope, now: now) else { return nil }
            didRestart = restarted
        }
        envelope.path.append(request.localPeer.id)
        return Reception(
            peer: envelope.origin, body: envelope.body,
            forward: forwardingData(for: envelope, preparesAudio: preparesAudioForwarding), didRestart: didRestart,
            path: envelope.path)
    }

    private mutating func receiveControl(_ envelope: GroupRelayEnvelope, now: TimeInterval) -> Bool? {
        let id = envelope.origin.id
        let isPresence = envelope.body == .presence
        var didRestart = false
        guard var member = member(for: envelope, now: now) else { return nil }
        if member.epoch != envelope.epoch {
            guard isPresence, !member.retired.contains(envelope.epoch) else { return nil }
            didRestart = true
            let retired = Array((member.retired + [member.epoch]).suffix(8))
            member = Member(peer: envelope.origin, epoch: envelope.epoch, retired: retired, lastActivity: now)
        }
        guard !isPresence || envelope.sequence > member.presenceSequence,
              member.accept(envelope.sequence) else { return nil }
        if isPresence, member.left || now - member.lastActivity >= Self.presenceLifetime {
            // A fresh presence after absence is a new admission boundary even
            // when the sender kept its transport epoch during the outage.
            member.membershipID = UUID()
            didRestart = true
        }
        if isPresence {
            continuationDeadline = continuationDeadline ?? .now.advanced(by: .seconds(86400))
            member.lastActivity = now; member.presenceSequence = envelope.sequence; member.left = false
            member.peer = envelope.origin; member.internetReady = envelope.internetReady
        }
        if envelope.body == .leave { member.left = true; member.presenceSequence = envelope.sequence }
        peers[id] = member
        return didRestart
    }

    private func forwardingData(for envelope: GroupRelayEnvelope, preparesAudio: Bool) -> Data? {
        guard envelope.path.count < 8 else { return nil }
        if case .audio = envelope.body, !preparesAudio { return nil }
        return try? encode(envelope)
    }

    private mutating func member(for envelope: GroupRelayEnvelope, now: TimeInterval) -> Member? {
        let peerID = envelope.origin.id
        if let member = peers[peerID] { return member }
        guard envelope.body == .presence else { return nil }
        if peers.count >= 7 {
            let expired = peers.filter { $0.value.left || now - $0.value.lastActivity >= Self.presenceLifetime }
            guard let oldest = expired.min(by: { $0.value.lastActivity < $1.value.lastActivity }) else { return nil }
            peers[oldest.key] = nil
        }
        let member = Member(peer: envelope.origin, epoch: envelope.epoch, lastActivity: now)
        peers[peerID] = member
        return member
    }

    func membershipID(for peerID: PeerID, now: TimeInterval) -> UUID? {
        guard let member = peers[peerID], !member.left,
              now - member.lastActivity < Self.presenceLifetime else { return nil }
        return member.membershipID
    }

    func members(now: TimeInterval) -> [PeerDescriptor] {
        peers.values.filter { !$0.left && now - $0.lastActivity < Self.presenceLifetime }
            .map(\.peer).sorted { $0.id.rawValue < $1.id.rawValue }
    }
    func internetGateways(now: TimeInterval) -> Set<PeerID> {
        Set(
            peers.values.filter { !$0.left && $0.internetReady && now - $0.lastActivity < Self.presenceLifetime }
                .map { $0.peer.id })
    }
    private func encode(_ envelope: GroupRelayEnvelope) throws -> Data {
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        guard let credential = request.credential else { return try encoder.encode(envelope.withoutSendQueueAge()) }
        let data = try encoder.encode(envelope)
        let sealed = try AES.GCM.seal(data, using: SymmetricKey(data: credential.sharedSecret))
        guard let combined = sealed.combined else { throw CryptoKitError.incorrectParameterSize }
        return combined
    }
    private func decode(_ data: Data) throws -> GroupRelayEnvelope {
        let decoder = PropertyListDecoder()
        guard let credential = request.credential else {
            return try decoder.decode(GroupRelayEnvelope.self, from: data).withoutSendQueueAge()
        }
        let plain = try AES.GCM.open(
            AES.GCM.SealedBox(combined: data), using: SymmetricKey(data: credential.sharedSecret))
        return try decoder.decode(GroupRelayEnvelope.self, from: plain)
    }
}
