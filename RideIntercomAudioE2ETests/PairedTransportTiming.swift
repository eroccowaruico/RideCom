import CryptoKit
import Foundation
@_spi(Validation) import RTC
import Synchronization
import XCTest

#if DEBUG
final class PairedTransportTiming: Sendable {
    struct Packet: Encodable {
        var capture: Double?
        var dequeued: Double?
        var relaySend: Double?
        var dataChannelSend: Double?
        var dataChannelReceive: Double?
        var relayReceive: Double?

        mutating func record(_ sample: AudioTransportTiming.Sample) {
            if let capture = sample.capture { self.capture = capture }
            switch sample.stage {
            case .dequeued: break
            case .relaySend: relaySend = sample.uptime
            case .dataChannelSend: dataChannelSend = sample.uptime
            case .dataChannelReceive: dataChannelReceive = sample.uptime
            case .relayReceive: relayReceive = sample.uptime
            }
        }
    }

    private let samples = Mutex<[AudioTransportTiming.Sample]>([])
    private let capacity = 16_384

    func start() {
        AudioTransportTiming.observe { [self] sample in
            samples.withLock { if $0.count < capacity { $0.append(sample) } }
        }
    }

    func finish() -> [Packet] {
        AudioTransportTiming.observe(nil)
        let observations = samples.withLock { $0 }
        var dequeueTimes: [Double: Double] = [:]
        var packets: [SHA256.Digest: Packet] = [:]
        for sample in observations {
            if sample.stage == .dequeued, let capture = sample.capture {
                dequeueTimes[capture] = sample.uptime
            }
            guard let key = sample.packetKey else { continue }
            packets[key, default: Packet()].record(sample)
        }
        XCTAssertLessThan(observations.count, capacity, "Transport timing trace reached its limit")
        return packets.values.compactMap { packet in
            guard let capture = packet.capture else { return nil }
            var packet = packet
            if packet.relaySend != nil { packet.dequeued = dequeueTimes[capture] }
            return packet
        }.sorted { ($0.capture ?? 0) < ($1.capture ?? 0) }
    }
}

extension AudioE2ETests {
    func attachTransportTiming(_ timing: PairedTransportTiming, role: String) {
        let packets = timing.finish()
        XCTAssertTrue(packets.contains { packet in
            guard let dequeued = packet.dequeued, let relay = packet.relaySend, let send = packet.dataChannelSend
            else { return false }
            return dequeued <= relay && relay <= send
        }, "A transmitted fixture packet must be observed from dequeue to the DataChannel send call")
        XCTAssertTrue(packets.contains { packet in
            guard let callback = packet.dataChannelReceive, let relay = packet.relayReceive else { return false }
            return callback <= relay
        }, "A received fixture packet must be observed from the DataChannel callback to the relay")
        do {
            let attachment = XCTAttachment(data: try JSONEncoder().encode(packets),
                                           uniformTypeIdentifier: "public.json")
            attachment.name = "endpoint-\(role)-internet-recovery-transport-timing"
            attachment.lifetime = .keepAlways
            add(attachment)
        } catch {
            XCTFail("Cannot encode the transport timing attachment")
        }
    }
}
#endif
