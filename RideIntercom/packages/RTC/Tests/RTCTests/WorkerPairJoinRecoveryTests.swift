import Foundation
import Synchronization
import Testing
@testable import RTC

extension WorkerPairTests {
    @Test(.timeLimit(.minutes(1))) func failedJoinRecoversWithoutRestartingTheCall() async throws {
        let env = ProcessInfo.processInfo.environment
        let address = try #require(env["RIDEINTERCOM_PAIR_URL"])
        let url = try #require(URL(string: address))
        let marker = try #require(env["RIDEINTERCOM_PAIR_JOIN_RECOVERY_OFFER_MARKER"])
        let aliceWorker = try CloudflareRealtimeConfiguration(
            workerURL: url, accessToken: #require(env["RIDEINTERCOM_PAIR_TOKEN_A"]))
        let bobWorker = try CloudflareRealtimeConfiguration(
            workerURL: url, accessToken: #require(env["RIDEINTERCOM_PAIR_TOKEN_B"]))
        let routes = CallRouteConfiguration(
            enabledRoutes: [.webRTC], preferredRoute: .webRTC, selectionMode: .singleRoute)
        let credential = RTCCredential.derived(groupID: UUID().uuidString, secret: "synthetic-join-recovery")
        let call = makeRequest(configuration: routes, credential: credential)
        let route = WebRTCInternetRoute(
            cloudflareConfiguration: aliceWorker, engine: JoinRecoveryEngine(offerMarker: marker))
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
            credential: credential)
        await bob.join(.init(call: bobCall, cloudflare: bobWorker))
        try await eventually { bob.receivedPeerList }
        await manager.prepare(call)
        await manager.startConnection()
        let generation = await manager.generation
        let rejection = CallSessionError.connectionFailed(.webRTC, "Call join · HTTP 502")
        try await eventually { failures.withLock { $0.contains(rejection) } }
        try await eventually(attempts: 400) {
            bob.members == [call.localPeer.id.rawValue]
        }
        #expect(await manager.request == call)
        #expect(await manager.generation == generation)
        #expect(await manager.blocked[.webRTC] == nil)
        #expect(failures.withLock { $0 } == [rejection])
        #expect(bob.answers == 1 && bob.failures.isEmpty)
        #expect(try await CloudflareRealtimeSignalingClient.checkService(aliceWorker).activeSessions == 2)
        await manager.stopConnection()
        await bob.client.disconnect()
        try await eventually {
            try await CloudflareRealtimeSignalingClient.checkService(aliceWorker).activeSessions == 0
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
