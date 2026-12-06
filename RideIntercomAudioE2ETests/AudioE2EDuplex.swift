import Foundation
import XCTest
@testable import RideIntercom

extension AudioE2ETests {
    @MainActor
    func verifyDuplex(
        _ endpoint: AudioE2EEndpoint, invitation: URL?, routes: AudioE2ERouteFixture
    ) async throws {
        let observesAdmission = endpoint.run.dualRouteRole != nil || endpoint.run.checksInitialRecovery
        let admission = observesAdmission ? AudioE2EAdmissionTrace(viewModel: endpoint.viewModel) : nil
        if admission != nil { continueAfterFailure = true }
        let sampling = admission?.samplePeriodically()
        defer {
            sampling?.cancel()
            admission?.finish(in: self, run: endpoint.run)
        }
        try await runDuplex(endpoint, invitation: invitation, routes: routes, admission: admission)
        admission?.verifyContinuity(peerID: endpoint.run.otherMemberID)
        if endpoint.run.checksInitialRecovery { admission?.verifyInitialRecovery(run: endpoint.run) }
    }

    @MainActor
    private func runDuplex(
        _ endpoint: AudioE2EEndpoint, invitation: URL?, routes: AudioE2ERouteFixture, admission: AudioE2EAdmissionTrace?
    ) async throws {
        let run = endpoint.run
        let viewModel = endpoint.viewModel
        try await endpoint.waitForFirstParticipantIfNeeded()
        try await synchronizeStart(endpoint)
        let joiningStarted = ContinuousClock.now
        admission?.markJoinRequested()
        try await endpoint.join(invitation: invitation)
        admission?.sample()
        let trace = NetworkAudioTrace(
            pipeline: viewModel.audioPipeline, decodedProbe: endpoint.audio.decodedProbe
        )
        let originalTransmit = viewModel.audioPipeline.onTransmitPacket
        if run.recordsStartupAudio {
            // Joining binds the audio callbacks synchronously. Observe the
            // first packets without changing the callbacks during playback.
            viewModel.callSession.processReceivedAudio = trace.process
            viewModel.audioPipeline.onTransmitPacket = trace.transmitObserver(forwarding: originalTransmit)
        }
        defer {
            if run.recordsStartupAudio { viewModel.audioPipeline.onTransmitPacket = originalTransmit }
        }
        let waiting = AudioE2EWaitingCall(viewModel: viewModel)
        if run.mutedWait > 0 {
            XCTAssertTrue(viewModel.setCallMuted(true, for: waiting.reference))
        }
        if run.movesToBackground && run.waitsForLateParticipant {
            try await leaveForSettingsAfterStartingCall(viewModel: viewModel, joiningStarted: joiningStarted)
        }
        let barrier = try endpoint.makeBarrier()
        defer { attachEndpointStatus(endpoint) }
        if run.waitsForLateParticipant, run.role == "a" {
            try await verifyWaitingParticipant(endpoint, waiting: waiting)
        }
        let peerID = try await endpoint.waitForAuthenticatedPeer()
        if run.movesToBackground && !run.waitsForLateParticipant {
            try await leaveForSettingsAfterStartingCall(viewModel: viewModel, joiningStarted: joiningStarted)
        }
        let pair = AudioE2EPair(endpoint: endpoint, peerID: peerID, barrier: barrier)
        if run.deadlineTrial { return try await verifyTimedTrial(pair) }
        if run.waitsForLateParticipant {
            try await verifyLateParticipant(pair, routes: routes, waiting: waiting, joiningStarted: joiningStarted)
            return
        }
        #if DEBUG
        if let instrumentedRoutes = routes.instrumentedRoutes {
            try await verifyMixedRoutes(pair, routes: instrumentedRoutes)
            return
        }
        #endif
        if !run.recordsStartupAudio { viewModel.callSession.processReceivedAudio = trace.process }
        try await measureNetworkScenarios(pair, trace: trace)
    }

    @MainActor
    private func synchronizeStart(_ endpoint: AudioE2EEndpoint) async throws {
        let run = endpoint.run
        if run.checksInitialRecovery && run.role == "a" {
            try await AudioE2EWorker.waitForFirstParticipant(at: XCTUnwrap(endpoint.worker.url),
                room: endpoint.worker.room, token: run.identifier, timeout: 30)
        }
        guard let delay = run.dualRouteStartDelay else { return }
        try await AudioE2EWorker.waitForPairStage(
            at: XCTUnwrap(endpoint.worker.url), room: endpoint.worker.room, run: endpoint.run,
            phase: "asymmetric-ready-to-join", timeout: 30
        )
        if endpoint.run.role == "b" {
            try await Task.sleep(for: .seconds(delay))
        }
    }

    #if DEBUG
    @MainActor
    private func verifyMixedRoutes(_ pair: AudioE2EPair, routes: MixedRouteAudioE2E) async throws {
        try await routes.verify(test: self, pair: pair)
    }
    #endif
}

extension AudioE2EEndpoint {
    @MainActor
    func cleanUpInitialRecovery() async throws {
        guard run.checksInitialRecovery else { return }
        let url = try XCTUnwrap(worker.url)
        try await AudioE2EWorker.waitForPairStage(at: url, room: worker.room,
            run: run, phase: "initial-recovery-end", timeout: 15)
        viewModel.disconnect()
        do {
            try await AudioE2EWorker.waitForPairStage(at: url, room: worker.room,
                run: run, phase: "initial-recovery-cleanup", timeout: 15)
        } catch {
            if let fixture = worker.fixture {
                let evidence = await fixture.measurements()
                let counts = evidence["requests"] as? [String: Int] ?? [:]
                for name in ["ice", "ice-cancel", "join", "delete"] {
                    print("Audio E2E: initial recovery \(name) = \(counts[name, default: 0])")
                }
                for name in ["participants", "sockets"] {
                    print("Audio E2E: initial recovery \(name) = \(evidence[name] as? Int ?? -1)")
                }
            }
            throw error
        }
    }
}
