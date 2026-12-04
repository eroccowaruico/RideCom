import Foundation
import Network
import Synchronization
import Testing
@testable import RTC

extension RealtimeTransportTests {
    @Test func queuedLocalAudioExpiresWithoutPreventingFreshDatagrams() async throws {
        let queue = DispatchQueue(label: "rtc.local.expiration-test")
        let received = Mutex<[UInt8]>([])
        let timedOut = Mutex(false)
        let listener = try NWListener(using: .udp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            @Sendable func listen() {
                connection.receiveMessage { data, _, _, error in
                    if let marker = data?.first { received.withLock { $0.append(marker) } }
                    if error == nil { listen() }
                }
            }
            listen()
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        for _ in 0..<100 where listener.state != .ready { try await Task.sleep(for: .milliseconds(10)) }
        try #require(listener.state == .ready)
        let port = try #require(listener.port)

        let sender = NWConnection(host: .ipv4(.loopback), port: port, using: .udp)
        defer { sender.cancel() }
        sender.send(content: Data([1]), contentContext: LocalDatagramTransport.liveMediaContext(),
                    completion: .contentProcessed { error in
            if case .posix(.ETIMEDOUT) = error { timedOut.withLock { $0 = true } }
        })
        let control = NWConnection.ContentContext(identifier: "control", expiration: 0)
        sender.send(content: Data([2]), contentContext: control, completion: .contentProcessed { _ in })
        try await Task.sleep(for: .milliseconds(350))
        sender.start(queue: queue)
        for _ in 0..<100 where sender.state != .ready { try await Task.sleep(for: .milliseconds(10)) }
        try #require(sender.state == .ready)
        sender.send(content: Data([3]), contentContext: LocalDatagramTransport.liveMediaContext(),
                    completion: .contentProcessed { _ in })
        for _ in 0..<100 where received.withLock({ $0.count }) < 2 || !timedOut.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(timedOut.withLock { $0 })
        #expect(received.withLock { $0.sorted() } == [2, 3])
    }
}
