import Foundation
import RTC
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
        try verifyInternetObservation(network, peerID: pair.peerID, available: false, since: outageRequestedAt)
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
        try verifyInternetObservation(network, peerID: pair.peerID, available: true, since: recoveryRequestedAt)
        print("Audio E2E: Recovered Internet media \(execution) after \(outageObserved.duration(to: .now))")
    }

    @MainActor
    private func verifyInternetObservation(
        _ network: DiagnosticsNetworkView, peerID: String, available: Bool, since: Date
    ) throws {
        XCTAssertEqual(network.availability(for: .webRTC), available ? "Available" : "Unavailable")
        let availabilityTime = try XCTUnwrap(network.availabilityChangeTime(for: .webRTC))
        let peer = try XCTUnwrap(network.peerAuthenticationChanges[peerID])
        XCTAssertEqual(peer.state, available ? .authenticatedAgain : .noLongerAuthenticated)
        XCTAssertGreaterThanOrEqual(availabilityTime, since)
        XCTAssertGreaterThanOrEqual(peer.observedAt, since)
    }
}
