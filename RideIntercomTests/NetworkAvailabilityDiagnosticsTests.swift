import Foundation
import RTC
import Testing
@testable import RideIntercom

extension AppTests.DiagnosticsTests {
    @Test func networkPairsInternetFailureWithItsObservationTime() throws {
        let model = AppTestSupport.makeHarness().viewModel
        defer { model.disconnect() }
        let first = model.groups[0], second = model.groups[1]
        let network = DiagnosticsNetworkView(viewModel: model)
        model.selectGroup(first)
        #expect(network.connectionFailure?.observedAt == nil)

        let beforeFailure = Date()
        model.handleTransportEvent(.serviceError("Audio publishing · HTTP 502"))
        #expect(network.connectionFailure?.diagnosticDetail == "Audio publishing · HTTP 502")
        let firstTime = try #require(network.connectionFailure?.observedAt)
        #expect(firstTime >= beforeFailure)

        model.internetTransportFailure = .retrying("Audio publishing · HTTP 502",
            observedAt: Date(timeIntervalSince1970: 10))
        model.handleTransportEvent(.serviceError("Audio publishing · HTTP 502"))
        #expect(network.connectionFailure?.diagnosticDetail == "Audio publishing · HTTP 502")
        #expect((network.connectionFailure?.observedAt ?? .distantPast) >= beforeFailure)

        let beforeRejection = Date()
        model.handleTransportEvent(.serviceBlocked(.deviceCredentialRejected))
        let rejectedAt = try #require(network.connectionFailure?.observedAt)
        #expect(rejectedAt >= beforeRejection)
        #expect(network.connectionFailure?.diagnosticDetail == "Device credential rejected")
        model.handleTransportEvent(.routesChanged(.init(activeRoute: .multipeer, mediaRoute: .multipeer,
            availableRoutes: [.multipeer], isHandoverInProgress: false)))
        #expect(network.connectionFailure?.observedAt == rejectedAt)

        model.selectGroup(second, connectIfIdle: false)
        #expect(network.connectionFailure == nil)
        model.selectGroup(first, connectIfIdle: false)
        #expect(network.connectionFailure?.diagnosticDetail == "Device credential rejected")
        #expect(network.connectionFailure?.observedAt == rejectedAt)

        model.handleTransportEvent(.routesChanged(.init(activeRoute: .webRTC, mediaRoute: .webRTC,
            availableRoutes: [.webRTC], isHandoverInProgress: false)))
        #expect(network.connectionFailure == nil)
        model.handleTransportEvent(.serviceBlocked(.manualRecovery("Reconnect Internet manually.")))
        #expect(network.connectionFailure?.diagnosticDetail == "Reconnect Internet manually.")
        #expect(network.connectionFailure?.observedAt != nil)
        model.handleTransportEvent(.disconnected)
        #expect(network.connectionFailure == nil)
    }

    @Test func networkObservesAuthenticationLossAndReturnDuringTheSameCall() throws {
        let model = AppTestSupport.makeHarness().viewModel
        defer { model.disconnect() }
        let first = model.groups[0], second = model.groups[1]
        let peerID = "member-108", otherID = "member-215"
        let network = DiagnosticsNetworkView(viewModel: model)
        func authenticate(_ participants: [String]) {
            model.handleTransportEvent(.authenticated(members: participants.map {
                .init(peer: .init(id: .init(rawValue: $0), displayName: $0), route: .multipeer, isConnected: true)
            }))
        }

        model.selectGroup(first)
        model.handleTransportEvent(.connected(peerIDs: [peerID, otherID]))
        #expect(network.peerAuthenticationChanges.isEmpty)
        let beforeAuthentication = Date()
        authenticate([peerID, otherID, model.localMemberIdentity.memberID])
        let initial = try #require(network.peerAuthenticationChanges[peerID])
        let other = try #require(network.peerAuthenticationChanges[otherID])
        #expect(initial.state == .authenticated && initial.observedAt >= beforeAuthentication)
        #expect(network.peerAuthenticationChanges.count == 2)

        authenticate([otherID, peerID])
        #expect(network.peerAuthenticationChanges[peerID] == initial)
        let beforeLoss = Date()
        model.handleTransportEvent(.connected(peerIDs: [otherID]))
        let lost = try #require(network.peerAuthenticationChanges[peerID])
        #expect(lost.state == .noLongerAuthenticated && lost.observedAt >= beforeLoss)
        #expect(network.peerAuthenticationChanges[otherID] == other)
        model.handleTransportEvent(.connected(peerIDs: [peerID, otherID]))
        #expect(network.peerAuthenticationChanges[peerID] == lost)
        authenticate([peerID, otherID])
        let resumed = try #require(network.peerAuthenticationChanges[peerID])
        #expect(resumed.state == .authenticatedAgain && resumed.observedAt >= lost.observedAt)
        model.handleTransportEvent(.linkFailed(willRetry: true))
        #expect(network.peerAuthenticationChanges[otherID]?.state == .noLongerAuthenticated)

        model.selectGroup(second, connectIfIdle: false)
        #expect(network.peerAuthenticationChanges.isEmpty)
        model.selectGroup(first, connectIfIdle: false)
        #expect(network.peerAuthenticationChanges[peerID]?.state == .noLongerAuthenticated)
        model.handleTransportEvent(.disconnected)
        #expect(network.peerAuthenticationChanges.isEmpty)
        model.selectGroup(second)
        authenticate([peerID])
        #expect(network.peerAuthenticationChanges[peerID]?.state == .authenticated)
    }

    @Test func networkAvailabilityUsesOnlyTheSelectedCallReport() {
        let model = AppTestSupport.makeHarness().viewModel
        let first = IntercomSeedData.recentGroups[0], second = IntercomSeedData.recentGroups[1]
        let network = DiagnosticsNetworkView(viewModel: model)

        #expect(network.availability(for: .multipeer) == "Not measured")
        #expect(network.summaryText.contains("Connect to a group"))
        model.selectGroup(first)
        #expect(network.availability(for: .webRTC) == "Not measured")
        #expect(network.summaryText == "Network diagnostics")

        model.handleTransportEvent(.routesChanged(.init(activeRoute: .multipeer, mediaRoute: .multipeer,
            availableRoutes: [.multipeer, .webRTC], isHandoverInProgress: false)))
        #expect(network.availability(for: .multipeer) == "Available")
        #expect(network.availability(for: .webRTC) == "Available")

        model.handleTransportEvent(.routesChanged(.init(activeRoute: .multipeer, mediaRoute: .multipeer,
            availableRoutes: [.multipeer], isHandoverInProgress: false)))
        #expect(network.availability(for: .multipeer) == "Available")
        #expect(network.availability(for: .webRTC) == "Unavailable")
        let generation = model.connectionGeneration
        model.handleTransportEvent(.routeMetrics(.init(route: .multipeer, jitter: 0.003)))
        model.handleTransportEvent(.linkFailed(willRetry: true))
        #expect(model.lastRouteMetrics == nil)
        #expect(model.connectionGeneration == generation)
        #expect(network.availability(for: .multipeer) == "Available")

        model.handleTransportEvent(.routesChanged(.init(activeRoute: nil, mediaRoute: nil,
            availableRoutes: [], isHandoverInProgress: true)))
        #expect(network.availability(for: .multipeer) == "Unavailable")
        #expect(network.availability(for: .webRTC) == "Unavailable")

        model.handleTransportEvent(.routesChanged(.init(activeRoute: .webRTC, mediaRoute: .webRTC,
            availableRoutes: [.webRTC], isHandoverInProgress: false)))
        #expect(network.availability(for: .multipeer) == "Unavailable")
        #expect(network.availability(for: .webRTC) == "Available")
        model.handleTransportEvent(.routeMetrics(.init(route: .webRTC, jitter: 0.012)))
        model.handleTransportEvent(.networkDiagnostics(.init(routes: [
            .init(route: .webRTC, statistics: .init(roundTripTime: 0.042), eventDrops: [:])
        ])))
        #expect(network.summaryText == "Network diagnostics")
        #expect(network.routeMetrics?.jitter == 0.012)
        #expect(network.report?.routes.first?.statistics.roundTripTime == 0.042)
        model.selectGroup(second, connectIfIdle: false)
        #expect(model.activeGroupID == first.id)
        #expect(network.availability(for: .webRTC) == "Not measured")
        #expect(network.summaryText.contains("Connect to a group"))
        #expect(network.report == nil)
        #expect(network.routeMetrics == nil)
        model.selectGroup(first, connectIfIdle: false)
        #expect(network.availability(for: .webRTC) == "Available")
        #expect(network.routeMetrics?.jitter == 0.012)
        model.disconnect()
        model.selectGroup(second)
        #expect(network.availability(for: .webRTC) == "Not measured")
        model.disconnect()
    }

    @Test func networkShowsWhenEachRouteAvailabilityLastChanged() throws {
        let model = AppTestSupport.makeHarness().viewModel
        defer { model.disconnect() }
        let first = model.groups[0], second = model.groups[1]
        let network = DiagnosticsNetworkView(viewModel: model)
        func report(_ routes: Set<RouteKind>, preferred: RouteKind?) {
            model.handleTransportEvent(.routesChanged(.init(activeRoute: preferred, mediaRoute: preferred,
                availableRoutes: routes, isHandoverInProgress: false)))
        }

        model.selectGroup(first)
        #expect(network.availability(for: .webRTC) == "Not measured")
        report([], preferred: nil)
        #expect(network.availability(for: .webRTC) == "Unavailable")
        #expect(network.availabilityChangeTime(for: .webRTC) == nil)

        let beforeLocal = Date()
        report([.multipeer], preferred: .multipeer)
        let local = try #require(network.availabilityChangeTime(for: .multipeer))
        #expect(local >= beforeLocal)
        #expect(network.availabilityChangeTime(for: .webRTC) == nil)

        report([.multipeer, .webRTC], preferred: .webRTC)
        let internet = try #require(network.availabilityChangeTime(for: .webRTC))
        #expect(network.availabilityChangeTime(for: .multipeer) == local)
        report([.multipeer, .webRTC], preferred: .multipeer)
        #expect(network.availabilityChangeTime(for: .webRTC) == internet)

        let beforeLoss = Date()
        report([], preferred: nil)
        let loss = try #require(network.availabilityChangeTime(for: .webRTC))
        #expect(loss >= beforeLoss)
        #expect(network.availabilityChangeTime(for: .multipeer) == loss)
        #expect(network.availability(for: .multipeer) == "Unavailable")
        model.handleTransportEvent(.linkFailed(willRetry: true))
        #expect(network.availabilityChangeTime(for: .webRTC) == loss)

        model.selectGroup(second, connectIfIdle: false)
        #expect(network.availabilityChangeTime(for: .webRTC) == nil)
        model.selectGroup(first, connectIfIdle: false)
        #expect(network.availabilityChangeTime(for: .webRTC) == loss)
        model.handleTransportEvent(.disconnected)
        #expect(network.availabilityChangeTime(for: .webRTC) == nil)
        model.selectGroup(second)
        report([.webRTC], preferred: .webRTC)
        #expect(network.availabilityChangeTime(for: .webRTC) == nil)
    }
}
