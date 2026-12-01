import Foundation
import Testing
@testable import RTC

extension CloudflareClientTests {
    @Test func publicationCredentialRejectionReleasesTheJoinedSession() async throws {
        SFUHTTPStub.reset(rejectedStage: "publish", rejectedStatus: 401)
        let client = makeClient()
        var events = client.events.makeAsyncIterator()
        await client.connect(try request())
        guard case .iceServers = await events.next() else { Issue.record("Expected ICE"); return }
        #expect(await events.next() == .connected)
        await client.sendOffer(.init(kind: .offer, sdp: "offer"), to: .init(rawValue: "cloudflare-sfu"))
        guard case .dataChannels = await events.next(), case .answer = await events.next() else {
            Issue.record("Expected the joined session")
            return
        }
        await client.startPublishing()

        #expect(await events.next() == .blocked(.deviceCredentialRejected))
        let calls = SFUHTTPStub.requests
        #expect(calls.map(\.httpMethod) == ["POST", "POST", "POST", "DELETE"])
        let publication = try #require(calls.first { $0.url?.path.hasSuffix("/publish") == true })
        #expect(calls.last?.url?.appendingPathComponent("publish") == publication.url)
        await client.disconnect()
        #expect(SFUHTTPStub.requests.count == calls.count)
    }

    @Test(arguments: ["ice", "join", "publish"], [true, false])
    func onlyRequestFrequencyLimitProvidesRetryDelay(stage: String, frequencyLimit: Bool) async throws {
        SFUHTTPStub.reset(delayFirstDelete: frequencyLimit, rejectedStage: stage, rejectedStatus: 429,
                          rejectedCode: frequencyLimit ? "api_rate_limited" : "", retryAfter: "60")
        let client = makeClient()
        let request = try request()
        var events = client.events.makeAsyncIterator()
        let offer = WebRTCSessionDescription(kind: .offer, sdp: "offer")
        let sfu = PeerID(rawValue: "cloudflare-sfu")
        if stage != "ice" {
            await client.connect(request)
            guard case .iceServers = await events.next() else { Issue.record("Expected ICE"); return }
            #expect(await events.next() == .connected)
        }
        if stage == "publish" {
            await client.sendOffer(offer, to: sfu)
            guard case .dataChannels = await events.next(), case .answer = await events.next() else {
                Issue.record("Expected the joined session")
                return
            }
        }
        let attempt = Task {
            switch stage {
            case "ice": await client.connect(request)
            case "join": await client.sendOffer(offer, to: sfu)
            default: await client.startPublishing()
            }
        }
        let expectations = [
            "ice": ("\(String(localized: "ICE preparation")) · HTTP 429", 1),
            "join": ("\(String(localized: "Call join")) · HTTP 429", 2),
            "publish": ("\(String(localized: "Audio publishing")) · HTTP 429", 3)
        ]
        let (message, posts) = try #require(expectations[stage])
        #expect(await events.next() == .failed(message, retryAfter: frequencyLimit ? 60 : nil))
        if frequencyLimit { #expect(SFUHTTPStub.didFinishDelete) }
        await attempt.value
        #expect(SFUHTTPStub.requests.filter { $0.httpMethod == "POST" }.count == posts)
        #expect(SFUHTTPStub.requests.last?.httpMethod == "DELETE")
        await client.disconnect()
    }
}

@Test(arguments: [false, true])
func automaticRecoveryRespectsTheServerDelay(cancel: Bool) async throws {
    let signaling = FakeWebRTCSignalingClient(), engine = FakeWebRTCEngine()
    let route = WebRTCInternetRoute(
        cloudflareConfiguration: try makeCloudflareConfiguration(), signalingClient: signaling, engine: engine)
    let configuration = CallRouteConfiguration(
        enabledRoutes: [.webRTC], preferredRoute: .webRTC, selectionMode: .singleRoute)
    let manager = RouteManager(routes: [route], configuration: configuration)
    await manager.prepare(makeRequest(configuration: configuration))
    await manager.startConnection()
    for _ in 0..<100 where signaling.configurations.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try #require(signaling.configurations.count == 1)

    let rejectedAt = ProcessInfo.processInfo.systemUptime
    signaling.yield(.failed("ICE preparation · HTTP 429", retryAfter: 60))
    for _ in 0..<100 where await manager.retries[.webRTC] == nil { try await Task.sleep(for: .milliseconds(10)) }
    let deadline = try #require(await manager.retries[.webRTC]?.deadline)
    #expect(engine.closeCount == 1 && signaling.disconnectCount == 1)
    #expect(deadline >= rejectedAt + 60)
    await manager.retryDueRoutes(at: rejectedAt + 30)
    #expect(signaling.configurations.count == 1)
    if cancel { await manager.stopConnection() }
    await manager.retryDueRoutes(at: deadline)
    if !cancel {
        for _ in 0..<100 where signaling.configurations.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
    }
    #expect(signaling.configurations.count == (cancel ? 1 : 2))
    await manager.stopConnection()
}
