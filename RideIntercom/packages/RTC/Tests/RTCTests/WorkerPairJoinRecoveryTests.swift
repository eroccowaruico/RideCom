import Foundation
import Synchronization
import Testing
@testable import RTC

extension WorkerPairTests {
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func initialFailureRecoversWithoutRestartingTheCall(limitsICE: Bool) async throws {
        let env = ProcessInfo.processInfo.environment
        let scenario = try InitialRecoveryScenario(limitsICE: limitsICE, environment: env)
        let address = try #require(env["RIDEINTERCOM_PAIR_URL"])
        let url = try #require(URL(string: address))
        let aliceWorker = try CloudflareRealtimeConfiguration(
            workerURL: url, accessToken: #require(env["RIDEINTERCOM_PAIR_TOKEN_A"]))
        let bobWorker = try CloudflareRealtimeConfiguration(
            workerURL: url, accessToken: #require(env["RIDEINTERCOM_PAIR_TOKEN_B"]))
        let routes = CallRouteConfiguration(
            enabledRoutes: [.webRTC], preferredRoute: .webRTC, selectionMode: .singleRoute)
        let call = makeRequest(configuration: routes, credential: scenario.credential)
        let route = WebRTCInternetRoute(
            cloudflareConfiguration: aliceWorker, engine: JoinRecoveryEngine(offerMarker: scenario.offerMarker))
        let manager = RouteManager(routes: [route], configuration: routes)
        let bob = PairEndpoint()
        let bobListener = bob.listen()
        defer { bobListener.cancel() }
        let failures = Mutex<[CallSessionError]>([])
        let observer = Task {
            for await event in manager.events {
                if case .error(let error) = event { failures.withLock { $0.append(error) } }
            }
        }
        defer { observer.cancel() }
        let bobCall = CallStartRequest(
            sessionID: "join-recovery-peer", localPeer: .init(id: .init(rawValue: "bob"), displayName: "Bob"),
            credential: scenario.credential)
        await bob.join(.init(call: bobCall, cloudflare: bobWorker))
        try await eventually { bob.receivedPeerList }
        await manager.prepare(call)
        let start = ContinuousClock.now
        await manager.startConnection()
        let generation = await manager.generation
        try await eventually { failures.withLock { $0.contains(scenario.rejection) } }
        try await eventually(attempts: 400) {
            bob.members == [call.localPeer.id.rawValue]
        }
        #expect(await manager.request == call)
        #expect(await manager.generation == generation)
        #expect(await manager.blocked[.webRTC] == nil)
        #expect(start.duration(to: .now) >= scenario.minimumWait)
        #expect(failures.withLock { $0 } == [scenario.rejection])
        #expect(bob.answers == 1 && bob.failures.isEmpty)
        #expect(try await CloudflareRealtimeSignalingClient.checkService(aliceWorker).activeSessions == 2)
        await manager.stopConnection()
        await bob.client.disconnect()
        try await eventually {
            try await CloudflareRealtimeSignalingClient.checkService(aliceWorker).activeSessions == 0
        }
    }
}

private struct InitialRecoveryScenario {
    let credential: RTCCredential
    let offerMarker: String
    let rejection: CallSessionError
    let minimumWait: Duration

    init(limitsICE: Bool, environment: [String: String]) throws {
        if limitsICE {
            let room = try #require(environment["RIDEINTERCOM_PAIR_RATE_LIMITED_ICE_ROOM"])
            credential = .init(groupHash: room, sharedSecret: Data(repeating: 3, count: 32))
            offerMarker = ""
            rejection = .connectionFailed(.webRTC, "ICE preparation · HTTP 429")
            minimumWait = .seconds(3)
        } else {
            credential = .derived(groupID: UUID().uuidString, secret: "synthetic-join-recovery")
            offerMarker = try #require(environment["RIDEINTERCOM_PAIR_JOIN_RECOVERY_OFFER_MARKER"])
            rejection = .connectionFailed(.webRTC, "Call join · HTTP 502")
            minimumWait = .zero
        }
    }
}

private final class JoinRecoveryEngine: NativeWebRTCEngine, @unchecked Sendable {
    private let offerMarker: String

    init(offerMarker: String) {
        self.offerMarker = offerMarker
        super.init()
    }

    override var isAvailable: Bool { true }

    override func configureIceServers(_ servers: [WebRTCIceServer]) async -> Bool { !servers.isEmpty }

    override func makeOffer(for peerID: PeerID) async -> WebRTCSessionDescription? {
        .init(kind: .offer, sdp: PairEndpoint.sdp + offerMarker + "\r\n")
    }

    override func acceptAnswer(_ answer: WebRTCSessionDescription, from peerID: PeerID) async -> Bool {
        emit(.connectionStateChanged(.connected))
        return true
    }
}
