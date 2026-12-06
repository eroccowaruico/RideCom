import Foundation
import Synchronization
import Testing
@testable import RTC

@Suite(.serialized)
struct CloudflareLateJoinTests {
    @Test(.timeLimit(.minutes(1)))
    func stoppingDoesNotDiscardCleanupOfAnAlreadyStartedJoin() async throws {
        LateJoinFixture.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LateJoinFixture.self]
        let client = CloudflareRealtimeSignalingClient(session: URLSession(configuration: configuration))
        let initial = try CloudflareClientTests().request()
        var replacement = initial
        replacement.call.sessionID = "replacement"
        let sfu = PeerID(rawValue: "cloudflare-sfu")
        let events = client.events
        let answers = Mutex<[String]>([])
        let observer = Task {
            for await event in events {
                if case .answer(let answer, _) = event { answers.withLock { $0.append(answer.sdp) } }
            }
        }
        defer { observer.cancel() }

        await client.connect(initial)
        let (waiting, release) = AsyncStream<Void>.makeStream()
        let cancelledBeforeStart = Task {
            for await _ in waiting { break }
            await client.sendOffer(.init(kind: .offer, sdp: "cancelled"), to: sfu)
        }
        cancelledBeforeStart.cancel()
        release.finish()
        await cancelledBeforeStart.value
        #expect(LateJoinFixture.joinCount == 0)

        let joining = Task { await client.sendOffer(.init(kind: .offer, sdp: "previous"), to: sfu) }
        defer { LateJoinFixture.finishFirstJoin() }
        try await eventually { LateJoinFixture.hasHeldResponse }
        joining.cancel()
        let stopped = Mutex(false)
        let stopping = Task {
            await client.disconnect()
            stopped.withLock { $0 = true }
        }
        try await eventually { stopped.withLock { $0 } }
        await stopping.value
        await client.sendOffer(.init(kind: .offer, sdp: "ended"), to: sfu)
        #expect(LateJoinFixture.joinCount == 1)
        await client.connect(replacement)
        await client.sendOffer(.init(kind: .offer, sdp: "current"), to: sfu)
        try await eventually { answers.withLock { $0.contains("session-2") } }

        LateJoinFixture.finishFirstJoin()
        await joining.value
        #expect(LateJoinFixture.releasedSessions == ["session-1"])
        #expect(answers.withLock { $0 } == ["session-2"])
        await client.sendOffer(.init(kind: .offer, sdp: "duplicate"), to: sfu)
        await client.disconnect()
        #expect(LateJoinFixture.joinCount == 2)
        #expect(LateJoinFixture.releasedSessions == ["session-1", "session-2"])
    }
}

private final class LateJoinFixture: URLProtocol, @unchecked Sendable {
    private struct State {
        var joinCount = 0
        var releasedSessions: [String] = []
        var heldResponse: (request: ObjectIdentifier, finish: @Sendable () -> Void)?
    }

    private static let state = Mutex(State())
    static var hasHeldResponse: Bool { state.withLock { $0.heldResponse != nil } }
    static var joinCount: Int { state.withLock { $0.joinCount } }
    static var releasedSessions: [String] { state.withLock { $0.releasedSessions } }

    static func reset() { state.withLock { $0 = State() } }

    static func finishFirstJoin() {
        let response = state.withLock {
            let response = $0.heldResponse?.finish
            $0.heldResponse = nil
            return response
        }
        response?()
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "worker.test" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body: String
        var holdsResponse = false
        if request.httpMethod == "POST", url.path.hasSuffix("/join") {
            let number = Self.state.withLock { $0.joinCount += 1; return $0.joinCount }
            let session = "session-\(number)"
            holdsResponse = number == 1
            body = """
                {"sessionId":"\(session)","expiresAt":9999999999999,"renewAfterSeconds":60,
                 "sessionDescription":{"type":"answer","sdp":"\(session)"}}
                """
        } else if request.httpMethod == "POST", url.path.contains("/ice/") {
            body = #"{"iceServers":[{"urls":["stun:127.0.0.1:9"]}]}"#
        } else {
            if request.httpMethod == "DELETE", url.path.contains("/sessions/") {
                Self.state.withLock { $0.releasedSessions.append(url.lastPathComponent) }
            }
            body = "{}"
        }
        let finish: @Sendable () -> Void = { [self] in
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if holdsResponse {
            Self.state.withLock { $0.heldResponse = (ObjectIdentifier(self), finish) }
        } else {
            finish()
        }
    }

    override func stopLoading() {
        Self.state.withLock {
            if $0.heldResponse?.request == ObjectIdentifier(self) { $0.heldResponse = nil }
        }
    }
}
