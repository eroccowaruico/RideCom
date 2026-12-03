#if DEBUG
import Foundation
import XCTest
@testable import RTC
@testable import RideIntercom

@MainActor
func waitForMixedRoute(
    _ description: String, timeout: Duration = .seconds(12), condition: () -> Bool
) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    _ = try XCTUnwrap(condition() ? true : nil, description)
}

/// Count control from the actual QUIC route independently of the rendezvous.
@MainActor
final class LocalControlCounter {
    private(set) var receivedCount = 0
    private var task: Task<Void, Never>?

    init(route: LocalCallRoute, peer: PeerID) {
        let events = route.events
        task = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                if case .receivedApplicationData(.multipeer, let data) = event,
                   data.peerID == peer, data.message.delivery == .reliable {
                    receivedCount += 1
                }
            }
        }
    }

    func stop() { task?.cancel() }
}

struct MixedRouteCounts {
    let received: Int
    let decoded: Int
    let local: UInt64
}

struct MixedRouteSpeechMatch {
    let remote: Float
    let local: Float
}

struct MixedRouteExpectation {
    let expectsRemoteSpeech: Bool
    let blocked: Bool
}

@MainActor
func verifyMixedAudioRouteChange(
    _ viewModel: IntercomViewModel, peer: PeerID, from previous: RouteKind, to next: RouteKind, since: Date
) async throws {
    let network = DiagnosticsNetworkView(viewModel: viewModel)
    try await waitForMixedRoute("Network records the peer audio route change", timeout: .seconds(6)) {
        guard let change = network.audioRouteChanges[peer.rawValue] else { return false }
        return change.previousRoute == previous && change.currentRoute == next
            && change.observedAt >= since.timeIntervalSince1970
    }
}
#endif
