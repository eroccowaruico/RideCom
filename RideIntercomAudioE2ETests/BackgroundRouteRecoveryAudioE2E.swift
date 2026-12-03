import Foundation
#if DEBUG
@testable import RTC
#else
import RTC
#endif
import XCTest
@testable import RideIntercom

extension AudioE2ETests {
    @MainActor
    func verifyBackgroundInternetRecovery(
        _ pair: AudioE2EPair
    ) async throws {
        let endpoint = pair.endpoint
        let viewModel = endpoint.viewModel
        let run = endpoint.run
        let workerURL = try XCTUnwrap(endpoint.worker.url)
        let execution = run.movesToBackground ? "in the OS background" : "on the Mac"
        func signalOutage(_ phase: String) async throws {
            try await AudioE2EWorker.signalInternetOutage(
                phase, at: workerURL, room: endpoint.worker.room, token: run.identifier, participantID: run.memberID
            )
        }
        checkBackgroundIfRequested(run.movesToBackground)
        let callDeadline = viewModel.callDisconnectDeadline
        let network = DiagnosticsNetworkView(viewModel: viewModel)
        XCTAssertEqual(network.availability(for: .webRTC), "Available")
        XCTAssertEqual(network.peerAuthenticationChanges[pair.peerID]?.state, .authenticated)
        let outageRequestedAt = Date()
        try await signalOutage("ready")
        try await waitUntil(
            seconds: 25, description: "The Internet route and authenticated peer are lost \(execution)",
            status: endpoint.status
        ) {
            viewModel.availableCallRoutes.isEmpty && viewModel.authenticatedPeerIDs.isEmpty
        }
        try checkRouteChange(network, route: .webRTC, peerID: pair.peerID, available: false, since: outageRequestedAt)
        let outageObserved = ContinuousClock.now
        let packetsAtLoss = viewModel.receivedVoicePacketCount
        repeat {
            checkBackgroundIfRequested(run.movesToBackground)
            XCTAssertEqual(viewModel.activeGroupID, run.groupID)
            XCTAssertTrue(viewModel.availableCallRoutes.isEmpty)
            XCTAssertTrue(viewModel.isAudioReady)
            XCTAssertEqual(viewModel.receivedVoicePacketCount, packetsAtLoss)
            try await Task.sleep(for: .milliseconds(100))
        } while outageObserved.duration(to: .now) < .seconds(2)
        print("Audio E2E: Observed Internet route loss \(execution) without stopping native audio")
        let recoveryRequestedAt = Date()
        try await signalOutage("observed")
        try await waitUntil(
            seconds: 45, description: "The same call recovers its authenticated peer and media \(execution)",
            status: endpoint.status
        ) {
            viewModel.availableCallRoutes == [.webRTC] && viewModel.authenticatedPeerIDs == [pair.peerID]
                && viewModel.isCallMediaStarted && viewModel.isAudioReady
                && IntercomViewModel.admittedMemberships(in: viewModel.peerProfiles).count == 1
        }
        checkBackgroundIfRequested(run.movesToBackground)
        XCTAssertEqual(viewModel.activeGroupID, run.groupID)
        XCTAssertEqual(viewModel.callDisconnectDeadline, callDeadline)
        try checkRouteChange(network, route: .webRTC, peerID: pair.peerID, available: true, since: recoveryRequestedAt)
        print("Audio E2E: Recovered Internet media \(execution) after \(outageObserved.duration(to: .now))")
    }

    @MainActor
    private func checkRouteChange(
        _ network: DiagnosticsNetworkView, route: RouteKind, peerID: String, available: Bool,
        since: Date, authenticationChanged: Bool = true
    ) throws {
        XCTAssertEqual(network.availability(for: route), available ? "Available" : "Unavailable")
        let availabilityTime = try XCTUnwrap(network.availabilityChangeTime(for: route))
        XCTAssertGreaterThanOrEqual(availabilityTime, since)
        let peer = try XCTUnwrap(network.peerAuthenticationChanges[peerID])
        if authenticationChanged {
            XCTAssertEqual(peer.state, available ? .authenticatedAgain : .noLongerAuthenticated)
            XCTAssertGreaterThanOrEqual(peer.observedAt, since)
        } else {
            XCTAssertNotEqual(peer.state, .noLongerAuthenticated)
        }
    }

    #if DEBUG
    @MainActor
    func verifyBackgroundLocalRecovery(
        _ pair: AudioE2EPair, routes: MixedRouteAudioE2E, expectsMediaDuringRecovery: Bool
    ) async throws {
        let viewModel = pair.endpoint.viewModel
        let barrier = pair.barrier
        let peerID = pair.peerID
        let groupID = pair.endpoint.run.groupID
        let callDeadline = viewModel.callDisconnectDeadline
        let oldMedia = try await routes.currentLocalMedia()
        let network = DiagnosticsNetworkView(viewModel: viewModel)
        XCTAssertEqual(network.availability(for: .multipeer), "Available")
        XCTAssertEqual(network.peerAuthenticationChanges[peerID]?.state, .authenticated)
        let outageRequestedAt = Date()
        try await barrier.meet("before-local-listener-loss")
        checkBackgroundIfRequested(true)
        let outageStarted = ContinuousClock.now
        try oldMedia.synchronized {
            let listenerFailed = try XCTUnwrap(oldMedia.onFailure)
            oldMedia.stop()
            listenerFailed("Local UDP listener interrupted by the audio E2E fixture")
        }
        XCTAssertNil(oldMedia.port)
        try await waitUntil(
            seconds: 2, description: "The Local route drops in the background",
            status: { viewModel.routeLabel },
            condition: {
                viewModel.availableCallRoutes.isEmpty
            }
        )
        try await verifyStableLocalOutage(viewModel, groupID: groupID)
        let authenticationLost = viewModel.authenticatedPeerIDs.isEmpty
        try checkRouteChange(network, route: .multipeer, peerID: peerID, available: false,
                                   since: outageRequestedAt, authenticationChanged: authenticationLost)
        let recoveryObservedAfter = Date()
        print("Audio E2E: Local listener loss in the background; authentication lost=\(authenticationLost)")

        try await waitUntil(
            seconds: 20, description: "The same call regains its Local route in the background",
            status: { viewModel.routeLabel },
            condition: {
                viewModel.availableCallRoutes == [.multipeer] && viewModel.authenticatedPeerIDs == [peerID]
                    && viewModel.isAudioReady && viewModel.isCallMediaStarted
            }
        )
        try await verifyReplacementListener(pair, routes: routes, replacing: oldMedia,
                                            expectsMediaDuringRecovery: expectsMediaDuringRecovery)
        checkBackgroundIfRequested(true)
        XCTAssertEqual(viewModel.activeGroupID, groupID)
        XCTAssertEqual(viewModel.callDisconnectDeadline, callDeadline)
        try checkRouteChange(network, route: .multipeer, peerID: peerID, available: true,
                                   since: recoveryObservedAfter, authenticationChanged: authenticationLost)
        let elapsed = outageStarted.duration(to: .now)
        print("Audio E2E: Recovered Local media with a new listener in the background after \(elapsed)")
    }

    @MainActor
    private func verifyStableLocalOutage(_ viewModel: IntercomViewModel, groupID: UUID) async throws {
        try await Task.sleep(for: .milliseconds(200))
        let packetsAtLoss = viewModel.receivedVoicePacketCount
        try await Task.sleep(for: .milliseconds(500))
        checkBackgroundIfRequested(true)
        XCTAssertTrue(viewModel.availableCallRoutes.isEmpty)
        XCTAssertTrue(viewModel.isAudioReady)
        XCTAssertEqual(viewModel.receivedVoicePacketCount, packetsAtLoss)
        XCTAssertEqual(viewModel.activeGroupID, groupID)
    }

    @MainActor
    private func verifyReplacementListener(
        _ pair: AudioE2EPair, routes: MixedRouteAudioE2E, replacing oldMedia: LocalDatagramTransport,
        expectsMediaDuringRecovery: Bool
    ) async throws {
        let viewModel = pair.endpoint.viewModel
        let peerID = pair.peerID
        let replacement = try await routes.currentLocalMedia()
        XCTAssertFalse(replacement === oldMedia)
        let peer = PeerID(rawValue: peerID)
        try await waitUntil(
            seconds: 10, description: "Replacement Local UDP is ready",
            status: { viewModel.routeLabel },
            condition: {
                replacement.isReady(for: peer)
                    && (!expectsMediaDuringRecovery || (replacement.statistics.receivedMediaDatagrams ?? 0) > 0)
            }
        )
    }
    #endif
}
