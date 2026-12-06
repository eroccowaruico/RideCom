import Foundation
import RTC
import XCTest
@testable import RideIntercom

extension AudioE2ETests {
    @MainActor
    func verifyDuplex(
        _ endpoint: AudioE2EEndpoint, invitation: URL?, routes: AudioE2ERouteFixture
    ) async throws {
        if endpoint.run.checksRapidRedial { return try await verifyRapidDuplex(endpoint) }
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

private extension AudioE2ETests {
    @MainActor
    func verifyRapidDuplex(_ endpoint: AudioE2EEndpoint) async throws {
        let viewModel = endpoint.viewModel
        let ended = try await verifyRapidRedial(endpoint)
        let idleReference = viewModel.currentCallReference
        print("Audio E2E: rapid end-to-start 3: \(ended.duration(to: .now))")
        try await endpoint.join(invitation: nil)
        XCTAssertNotEqual(viewModel.currentCallReference, idleReference)
        let trace = NetworkAudioTrace(pipeline: viewModel.audioPipeline, decodedProbe: endpoint.audio.decodedProbe)
        let barrier = try endpoint.makeBarrier()
        defer { attachEndpointStatus(endpoint) }
        let peerID = try await endpoint.waitForAuthenticatedPeer()
        viewModel.callSession.processReceivedAudio = trace.process
        let pair = AudioE2EPair(endpoint: endpoint, peerID: peerID, barrier: barrier)
        try await measureNetworkScenarios(pair, trace: trace)
        try await finishRapidRedial(endpoint)
    }

    @MainActor
    private func verifyRapidRedial(_ endpoint: AudioE2EEndpoint) async throws -> ContinuousClock.Instant {
        let run = endpoint.run
        let viewModel = endpoint.viewModel
        let url = try XCTUnwrap(endpoint.worker.url)
        XCTAssertEqual(url.host, "127.0.0.1")
        XCTAssertTrue(run.startsFromSavedGroup)
        XCTAssertEqual(run.enabledRoutes, [.webRTC])
        try await AudioE2EWorker.waitForPairStage(
            at: url, room: endpoint.worker.room, run: run, phase: "rapid-ready", timeout: 30)
        var previousEnd = ContinuousClock.now
        for cycle in 1...2 {
            if cycle > 1 { print("Audio E2E: rapid end-to-start \(cycle): \(previousEnd.duration(to: .now))") }
            let idleReference = viewModel.currentCallReference
            try await endpoint.join(invitation: nil)
            let reference = viewModel.currentCallReference
            XCTAssertNotEqual(reference, idleReference)
            _ = try await endpoint.waitForAuthenticatedPeer()
            print("Audio E2E: rapid call \(cycle) authenticated")
            try await AudioE2EWorker.waitForPairStage(
                at: url, room: endpoint.worker.room, run: run, phase: "rapid-end-\(cycle)", timeout: 15)
            viewModel.disconnect()
            previousEnd = .now
            XCTAssertNil(viewModel.activeGroupID)
            XCTAssertNotEqual(viewModel.currentCallReference, reference)
            // The next iteration starts without waiting for transport cleanup.
        }
        return previousEnd
    }

    @MainActor
    private func finishRapidRedial(_ endpoint: AudioE2EEndpoint) async throws {
        let run = endpoint.run
        let url = try XCTUnwrap(endpoint.worker.url)
        try await AudioE2EWorker.waitForPairStage(
            at: url, room: endpoint.worker.room, run: run, phase: "rapid-final-end", timeout: 15)
        endpoint.viewModel.disconnect()
        // Keep both app hosts alive until their asynchronous Worker exits have completed.
        do {
            try await AudioE2EWorker.waitForPairStage(
                at: url, room: endpoint.worker.room, run: run, phase: "rapid-final-cleanup", timeout: 15)
        } catch {
            await recordRapidRedialCleanup(endpoint)
            throw error
        }
        await recordRapidRedialCleanup(endpoint)
    }

    @MainActor
    private func recordRapidRedialCleanup(_ endpoint: AudioE2EEndpoint) async {
        guard let fixture = endpoint.worker.fixture else { return }
        let result = await fixture.measurements()
        let values = ["participants", "sockets", "socketsWithoutParticipant"].map {
            "\($0)=\(result[$0] as? Int ?? -1)"
        }
        let requests = result["requests"] as? [String: Int] ?? [:]
        let counts = ["join", "join-with-previous-session", "delete", "delete-unmatched"].map {
            "\($0)=\(requests[$0, default: 0])"
        }
        print("Audio E2E: rapid worker final " + (values + counts).joined(separator: " "))
        XCTAssertEqual(result["participants"] as? Int, 0)
        XCTAssertEqual(result["sockets"] as? Int, 0)
        XCTAssertGreaterThanOrEqual(requests["join", default: 0], 6)
    }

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
