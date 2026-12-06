import CallControl
import Dispatch
import Foundation
import RTC
import XCTest
@testable import RideIntercom

/// Records fixture state changes without retaining peer IDs or call references in evidence.
@MainActor
final class AudioE2EAdmissionTrace {
    private struct State: Encodable, Equatable {
        let joinRequested: Bool
        let presentedConnection: String
        let presence: String
        let standardStatus: String
        let internetFailure: String?
        let routes: [String]
        let enabledRoutes: [String]
        let connectedPeers: Int
        let authenticatedPeers: Int
        let hasVerifiedParticipant: Bool
        let callAccessAllowed: Bool
        let callAccessEstablished: Bool
        let audioReady: Bool
        let mediaStarted: Bool
        let sameCall: Bool?
        let sameDeadline: Bool?
    }

    private struct Sample: Encodable {
        let elapsedSeconds: Double
        let hostUptimeSeconds: Double
        let state: State
    }

    private let viewModel: IntercomViewModel
    private let started = ContinuousClock.now
    private var firstCall: AudioE2EWaitingCall?
    private var joinRequested = false
    private var samples: [Sample] = []

    init(viewModel: IntercomViewModel) {
        self.viewModel = viewModel
        sample()
    }

    func samplePeriodically() -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                self?.sample()
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
        }
    }

    func sample() {
        if firstCall == nil, viewModel.activeGroupID != nil {
            firstCall = AudioE2EWaitingCall(viewModel: viewModel)
        }
        let verified = IntercomViewModel.admittedMemberships(in: viewModel.currentRepresentativeProfiles)
        let state = State(
            joinRequested: joinRequested,
            presentedConnection: viewModel.presentedConnectionState.label, presence: viewModel.callPresenceLabel,
            standardStatus: viewModel.standardCallStatus.rawValue, internetFailure: internetFailure,
            routes: viewModel.availableCallRoutes.map(\.rawValue).sorted(),
            enabledRoutes: viewModel.enabledRTCTransportRoutes.map(\.rawValue).sorted(),
            connectedPeers: viewModel.connectedPeerIDs.count, authenticatedPeers: viewModel.authenticatedPeerIDs.count,
            hasVerifiedParticipant: !verified.isEmpty,
            callAccessAllowed: viewModel.canPrepareCallMedia,
            callAccessEstablished: viewModel.callAccessState.isEstablished, audioReady: viewModel.isAudioReady,
            mediaStarted: viewModel.isCallMediaStarted,
            sameCall: firstCall.map { $0.reference == viewModel.currentCallReference },
            sameDeadline: firstCall.map { $0.deadline == viewModel.callDisconnectDeadline }
        )
        guard state != samples.last?.state else { return }
        let elapsed = started.duration(to: .now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let uptime = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
        samples.append(.init(elapsedSeconds: seconds, hostUptimeSeconds: uptime, state: state))
    }

    private var internetFailure: String? {
        switch viewModel.internetTransportFailure {
        case .blocked: "blocked"
        case .retrying(let detail, _):
            switch detail {
            case "ICE preparation · HTTP 429": "ice-preparation-429"
            case _ where detail.hasSuffix("HTTP 502 · establish_data_channel"): "join-502-establish-data-channel"
            default: "retrying"
            }
        case nil: nil
        }
    }

    func markJoinRequested() {
        joinRequested = true
        sample()
    }

    func verifyContinuity(peerID: String) {
        XCTAssertNotNil(firstCall)
        XCTAssertEqual(firstCall?.reference, viewModel.currentCallReference)
        XCTAssertEqual(firstCall?.deadline, viewModel.callDisconnectDeadline)
        XCTAssertEqual(viewModel.callNetworkObservations.peerAuthentication[peerID]?.state, .authenticated)
    }

    func verifyInitialRecovery(run: AudioE2ENetworkRun) {
        let role = run.role
        let expectedFailure = run.checksInitialICERecovery ? "ice-preparation-429" : "join-502-establish-data-channel"
        let states = samples.map(\.state)
        let failures = Set(states.compactMap(\.internetFailure))
        XCTAssertEqual(failures, role == "a" ? [expectedFailure] : [])
        XCTAssertTrue(states.contains {
            $0.sameCall == true && $0.sameDeadline == true
                && $0.standardStatus == StandardCallStatus.connecting.rawValue
                && $0.authenticatedPeers == 0
                && (role != "a" || $0.internetFailure == expectedFailure)
        })
        XCTAssertTrue(states.contains {
            $0.standardStatus == StandardCallStatus.inCall.rawValue && $0.mediaStarted
        })
    }

    func finish(in test: XCTestCase, run: AudioE2ENetworkRun) {
        sample()
        do {
            let data = try JSONEncoder().encode(samples)
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.name = "endpoint-\(run.role)-admission-trace"
            attachment.lifetime = .keepAlways
            test.add(attachment)
        } catch {
            XCTFail("Could not attach the call admission timeline")
        }
    }
}
