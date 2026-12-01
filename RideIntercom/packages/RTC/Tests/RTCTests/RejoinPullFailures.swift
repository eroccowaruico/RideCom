import Foundation
import Synchronization

final class RejoinPullFailures: URLProtocol, @unchecked Sendable {
    private enum Step: Equatable { case idle, rateLimit, staleSnapshot, connectionLoss(remaining: Int), finished }

    private struct Scenario {
        var step = Step.idle
        var limitedAt: ContinuousClock.Instant?
        var resumedAt: ContinuousClock.Instant?
    }

    private static let scenario = Mutex(Scenario())
    static var injectedAll: Bool { scenario.withLock { $0.step == .finished } }
    static var rateLimitWait: Duration? {
        scenario.withLock {
            guard let start = $0.limitedAt, let end = $0.resumedAt else { return nil }
            return start.duration(to: end)
        }
    }
    static func arm() { scenario.withLock { $0 = Scenario(step: .rateLimit) } }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.path.hasSuffix("/pull") == true && scenario.withLock { $0.step != .idle && $0.step != .finished }
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let step = Self.scenario.withLock {
            let previous = $0.step
            switch previous {
            case .rateLimit: $0.limitedAt = .now; $0.step = .staleSnapshot
            case .staleSnapshot: $0.resumedAt = .now; $0.step = .connectionLoss(remaining: 3)
            case .connectionLoss(let remaining):
                $0.step = remaining > 1 ? .connectionLoss(remaining: remaining - 1) : .finished
            case .idle, .finished: break
            }
            return previous
        }
        if case .connectionLoss = step {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let limited = step == .rateLimit
        var headers = ["Content-Type": "application/json"]
        if limited { headers["Retry-After"] = "2" }
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: limited ? 429 : 403, httpVersion: nil, headerFields: headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body = limited ? #"{"code":"api_rate_limited"}"# : #"{"code":"peer_snapshot_changed"}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
