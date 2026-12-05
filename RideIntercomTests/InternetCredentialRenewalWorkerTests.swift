#if os(macOS)
import AuthenticationServices
import Foundation
import RTC
import Synchronization
import Testing
@testable import RideIntercom

extension GroupDeliveryWorkerTests {
    enum CredentialRenewalTrigger: CaseIterable { case outgoingCall, authenticatedPeer, restoredNetwork }

    @Test(.timeLimit(.minutes(1)))
    func idleDeviceRegistersAgainAfterTheWorkerRejectsItsSavedSession() async throws {
        try await withWorker {
            let origin = try #require(URL(string: "https://delivery.test"))
            let device = GroupDeliveryTestIdentity("idle-recovery-device", fixedWorkerOrigin: origin)
            let account = AccountFixture()
            defer { device.remove(); account.remove() }
            let session = workerSession()
            let client = InternetAccountClient(session: session)
            try await register(device)
            let old = try #require(try device.store.load())
            let principal = try device.principal
            try await client.revoke(old)
            try retainExpiredIdentity(on: device, principal: principal, credential: old)
            try await signInWithFixtureAppleToken(
                account.session, subject: device.memberID, client: client, origin: origin)

            let harness = AppTestSupport.makeHarness(accountSession: account.session, groups: [],
                internetSettingsStore: device.store, localMemberID: device.memberID)
            let model = harness.viewModel
            defer { model.disconnect() }
            model.automaticInternetEnrollment.client = client
            model.groupDeliveryNetworkPathChanged(isAvailable: false)
            try #require(model.hasInternetCredentials && model.localAccountPrincipal == principal)
            try #require(try device.signer.identity == nil)
            model.groupDeliveryNetworkPathChanged(isAvailable: true)
            let check = try #require(model.automaticInternetEnrollment.task)
            await check.value
            if let enrollment = model.automaticInternetEnrollment.task { await enrollment.value }

            let current = try #require(try device.store.load())
            let replaced = current != old
            #expect(replaced && model.localAccountPrincipal == principal)
            #expect(try device.store.loadIdentity(memberID: device.memberID) != nil)
            #expect(model.activeGroupID == nil && harness.callSession.connectCallCount == 0)
            await model.checkInternetService(session: session)
            #expect(model.internetCheckMessage.hasPrefix("Authorized."))
        }
    }

    private func retainExpiredIdentity(
        on device: GroupDeliveryTestIdentity, principal: AccountPrincipal, credential: CloudflareRealtimeConfiguration
    ) throws {
        let issuedAt = Date().addingTimeInterval(-3600)
        let expired = try testIdentityCertificate(
            userID: principal.userID, deviceID: device.store.accountDeviceID(), memberID: device.memberID,
            deviceKey: device.signer.publicKey, origin: credential.workerURL.absoluteString, now: issuedAt)
        let identity = try expired.verify(
            origin: credential.workerURL, trustedIssuerKey: expired.issuerKey, now: issuedAt)
        try device.store.save(
            url: credential.workerURL.absoluteString, token: credential.accessToken, identity: identity)
    }

    @Test(.timeLimit(.minutes(1)))
    func normalSignInEnrollsAndAdmitsTheWaitingInternetCall() async throws {
        try await withWorker {
            let origin = try #require(URL(string: "https://delivery.test"))
            let group = try #require(IntercomSeedData.recentGroups.first)
            let member = try #require(group.members.first)
            let caller = GroupDeliveryTestIdentity(member.id, fixedWorkerOrigin: origin)
            let account = AccountFixture()
            defer { caller.remove(); account.remove() }
            let session = workerSession()
            let client = InternetAccountClient(session: session)
            try await signInWithFixtureAppleToken(account.session, subject: member.id, client: client, origin: origin)

            GroupWorkerHTTPBridge.observedJoins.withLock { $0 = [] }
            defer { GroupWorkerHTTPBridge.observedJoins.withLock { $0 = nil } }
            let engine = WorkerJoinEngine()
            let adapter = workerJoinAdapter(memberID: member.id, session: session, engine: engine)
            let harness = AppTestSupport.makeHarness(
                accountSession: account.session, callSession: adapter, groups: [group],
                internetSettingsStore: caller.store, localMemberID: member.id)
            let model = harness.viewModel
            defer { model.disconnect() }
            model.automaticInternetEnrollment.client = client
            model.setRTCTransportRoutes([.webRTC])
            model.groupDeliveryNetworkPathChanged(isAvailable: false)
            try #require(model.startCall(to: .group(group.id), accountAccessID: model.accountAccessID))
            let call = model.currentCallReference
            let deadline = try #require(model.callDisconnectDeadline)
            try #require(model.setCallMuted(true, for: call))
            #expect(!model.hasInternetCredentials && !engine.receivedAnswer)

            model.groupDeliveryNetworkPathChanged(isAvailable: true)
            let enrollment = try #require(model.automaticInternetEnrollment.task)
            await enrollment.value

            try #require(try caller.store.load() != nil)
            #expect(try caller.store.loadIdentity(memberID: member.id) != nil)
            #expect(model.currentCallReference == call && model.callDisconnectDeadline == deadline && model.isMuted)
            await AppTestSupport.waitUntil(timeout: .seconds(8)) { engine.receivedAnswer }
            try #require(engine.receivedAnswer)
            let groupSecret = try #require(group.accessSecret)
            let room = RTCCredential.derived(groupID: group.id.uuidString, secret: groupSecret).groupHash
            let joins = GroupWorkerHTTPBridge.observedJoins.withLock { $0 }
            #expect(joins == [.init(path: "/api/rooms/\(room)/join", participantID: member.id)])
            await model.checkInternetService(session: session)
            #expect(model.internetCheckMessage.hasPrefix("Authorized."))
        }
    }

    enum InvitationEnrollmentOutcome: CaseIterable {
        case accepted, wrongAccount, expired, replaced, disabled, competingCall
    }

    @Test(.timeLimit(.minutes(1)), arguments: InvitationEnrollmentOutcome.allCases)
    func normalEnrollmentResolvesTheSameAccountInvitation(outcome: InvitationEnrollmentOutcome) async throws {
        try await withWorker {
            let origin = try #require(URL(string: "https://delivery.test"))
            let author = GroupDeliveryTestIdentity("invite-author")
            let knownRecipient = GroupDeliveryTestIdentity("invite-known-device")
            let receiver = GroupDeliveryTestIdentity("invite-new-device", fixedWorkerOrigin: origin)
            let account = AccountFixture()
            defer { author.remove(); knownRecipient.remove(); receiver.remove(); account.remove() }
            try await register(author)
            try await register(knownRecipient, appleSubject: "invite-recipient")
            let pair = AccountCallPair(try author.principal, try knownRecipient.principal)
            let client = InternetAccountClient(session: workerSession())
            let subject = outcome == .wrongAccount ? "invite-another-account" : "invite-recipient"
            try await signInWithFixtureAppleToken(account.session, subject: subject, client: client, origin: origin)

            let harness = AppTestSupport.makeHarness(accountSession: account.session, groups: [],
                internetSettingsStore: receiver.store, localMemberID: receiver.memberID)
            let model = harness.viewModel
            defer { model.disconnect() }
            model.automaticInternetEnrollment.client = client
            model.groupDeliveryNetworkPathChanged(isAvailable: false)
            let openedAt = Date().timeIntervalSince1970
            try await openInvitationBeforeConnection(
                outcome, model: model, author: author, recipient: knownRecipient, now: openedAt)
            #expect(model.groups.isEmpty)
            #expect(harness.callSession.connectCallCount == 0)
            if outcome == .disabled {
                model.setRTCTransportRoutes([.multipeer])
                model.groupDeliveryNetworkPathChanged(isAvailable: true)
                #expect(model.automaticInternetEnrollment.task == nil)
                #expect(model.automaticInternetEnrollment.waitingInvitation == nil)
                #expect(model.groupErrorMessage == nil)
                #expect(model.groups.isEmpty)
                return
            }
            if outcome == .replaced {
                let replacement = try accountInvitationURL(
                    from: author, to: knownRecipient, now: openedAt, secret: "new-invite-fixture")
                try model.acceptInviteURL(replacement, now: openedAt)
            }
            if outcome == .competingCall { try #require(model.createTalkGroup(name: "Other call")) }
            model.groupDeliveryNetworkPathChanged(isAvailable: true)
            let enrollment = try #require(model.automaticInternetEnrollment.task)
            await enrollment.value
            #expect(model.hasInternetCredentials)
            try verifyInvitationEnrollment(outcome, harness: harness, groupID: pair.id)
        }
    }

    private func openInvitationBeforeConnection(
        _ outcome: InvitationEnrollmentOutcome, model: IntercomViewModel,
        author: GroupDeliveryTestIdentity, recipient: GroupDeliveryTestIdentity, now: TimeInterval
    ) async throws {
        let url = try accountInvitationURL(from: author, to: recipient, now: now,
                                           lifetime: outcome == .expired ? 1.0 : 300)
        try model.acceptInviteURL(url, now: now)
        #expect(model.automaticInternetEnrollment.waitingInvitation != nil)
        #expect(model.groupErrorMessage == AccountInvitationAwaitingEnrollment.notice)
        if outcome == .expired {
            try await Task.sleep(for: .milliseconds(1100))
            #expect(model.automaticInternetEnrollment.task == nil)
            #expect(model.automaticInternetEnrollment.waitingInvitation != nil)
        }
    }

    private func signInWithFixtureAppleToken(
        _ session: AppleAccountSession, subject: String, client: InternetAccountClient, origin: URL
    ) async throws {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        session.prepare(request)
        let nonce = try #require(request.nonce)
        let apple: [String: String] = try await client.send(
            origin: origin, path: "fixture/apple-token", body: ["nonce": nonce, "subject": subject])
        let token = Data(try #require(apple["identityToken"]).utf8)
        try #require(session.completeSignIn(userID: subject, state: request.state, identityToken: token))
    }

    private func verifyInvitationEnrollment(
        _ outcome: InvitationEnrollmentOutcome, harness: AppTestSupport.Harness, groupID: UUID
    ) throws {
        switch outcome {
        case .accepted, .replaced:
            #expect(harness.viewModel.groups.map(\.id) == [groupID])
            #expect(harness.callSession.connectCallCount == 1)
            if outcome == .replaced {
                #expect(try harness.viewModel.groupRepository.credential(for: groupID)?.secret == "new-invite-fixture")
            }
        case .wrongAccount, .expired:
            #expect(harness.viewModel.groups.isEmpty)
            #expect(harness.callSession.connectCallCount == 0)
            let rejection: InviteRejection = outcome == .wrongAccount ? .wrongRecipient : .expired
            #expect(harness.viewModel.groupErrorMessage == rejection.notice)
        case .competingCall:
            let saved = try #require(harness.viewModel.groups.first)
            #expect(harness.viewModel.groups.map(\.name) == ["Other call"])
            #expect(harness.viewModel.activeGroupID == saved.id)
            #expect(harness.callSession.connectCallCount == 1)
        case .disabled:
            Issue.record("Disabled enrollment unexpectedly reached registration")
        }
    }

    private func accountInvitationURL(
        from author: GroupDeliveryTestIdentity, to recipient: GroupDeliveryTestIdentity, now: TimeInterval,
        lifetime: TimeInterval = 300, secret: String = "invite-enrollment-fixture"
    ) throws -> URL {
        let pair = AccountCallPair(try author.principal, try recipient.principal)
        let token = try GroupInviteToken.make(authority: testInvitationAuthority(), signer: author.signer,
            credential: .init(groupID: pair.id, secret: secret), groupName: "Direct call",
            inviterMemberID: author.memberID, recipientAccount: recipient.principal, issuedAt: now,
            expiresAt: now + lifetime)
        return try GroupInviteTokenCodec.joinURL(for: token)
    }

    @Test(.timeLimit(.minutes(1)), arguments: CredentialRenewalTrigger.allCases)
    func appRenewsTheCredentialForAnExistingWorkerCall(trigger: CredentialRenewalTrigger) async throws {
        try await withWorker(credentialRenewal: true) {
            let group = try #require(IntercomSeedData.recentGroups.first)
            let member = try #require(group.members.first)
            let otherMember = try #require(group.members.first { $0.id != member.id })
            let caller = GroupDeliveryTestIdentity(member.id, fixedWorkerOrigin: URL(string: "https://delivery.test"))
            let listener = GroupDeliveryTestIdentity(otherMember.id)
            let account = AccountFixture()
            defer { caller.remove(); listener.remove(); account.remove() }
            account.signIn(member.id)
            try await register(caller)
            try await register(listener)
            var callTime = Date().addingTimeInterval(-120)
            let harness = AppTestSupport.makeHarness(
                accountSession: account.session, groups: [group], internetSettingsStore: caller.store,
                localMemberID: member.id, callAccessNow: { callTime })
            let model = harness.viewModel
            let client = InternetAccountClient(session: workerSession())
            model.automaticInternetEnrollment.client = client
            defer { model.disconnect() }
            let credential = try #require(try caller.store.load())
            let receiver = try #require(try listener.store.load())
            let before = try #require(try caller.store.loadIdentity(memberID: member.id))
            let session = try await publishWorkerCall(client, peerID: member.id, credential: credential)
            let peerSession = try await publishWorkerCall(client, peerID: otherMember.id, credential: receiver)

            let renewalBoundary = Date(timeIntervalSince1970: before.expiresAt - 48 * 3600)
            callTime = renewalBoundary.addingTimeInterval(trigger == .authenticatedPeer ? -1800 : -1)
            model.setRTCTransportRoutes([.webRTC])
            model.groupDeliveryNetworkPathChanged(isAvailable: trigger != .restoredNetwork)
            #expect(model.automaticInternetEnrollment.task == nil)
            if trigger == .outgoingCall { callTime = renewalBoundary }
            try #require(model.startCall(to: .group(group.id), accountAccessID: model.accountAccessID))
            let call = model.currentCallReference
            let deadline = try #require(model.callDisconnectDeadline)
            try #require(model.setCallMuted(true, for: call))

            if trigger == .authenticatedPeer { callTime = renewalBoundary }
            harness.callSession.authenticate([otherMember.id], route: .webRTC)
            if trigger == .restoredNetwork {
                callTime = renewalBoundary
                model.groupDeliveryNetworkPathChanged(isAvailable: true)
            }
            let renewal = try #require(model.automaticInternetEnrollment.task)
            await renewal.value

            try verifyRenewedCredential(caller.store, before: before, credential: credential)
            #expect(model.currentCallReference == call && model.isMuted && model.callDisconnectDeadline == deadline)
            #expect(model.authenticatedPeerIDs == [otherMember.id])
            #expect(harness.callSession.connectCallCount == 1 && harness.callSession.retriedInternetRouteCount == 0)
            try await verifyWorkerCall(client, session: session, peerID: otherMember.id, credential: credential)
            let _: WorkerCallReply = try await client.send(
                origin: receiver.workerURL, path: peerSession, method: "DELETE", token: receiver.accessToken)
        }
    }

    private func verifyRenewedCredential(
        _ store: InternetConnectionSettingsStore, before: VerifiedDeviceIdentity,
        credential: CloudflareRealtimeConfiguration
    ) throws {
        let after = try #require(try store.loadIdentity(memberID: before.memberID))
        #expect(after.expiresAt == before.expiresAt + 28 * 86_400)
        #expect(after.sessionBinding == before.sessionBinding && after.deviceKey == before.deviceKey)
        let keptCredential = try store.load() == credential
        #expect(keptCredential)
    }

    private func workerJoinAdapter(
        memberID: String, session: URLSession, engine: WorkerJoinEngine
    ) -> RideIntercomCallSessionAdapter {
        RideIntercomCallSessionAdapter(memberID: memberID, sessionFactory: { routes, source in
            RTC.CallSessionFactory.makeSession(.init(
                routeConfiguration: .init(enabledRoutes: routes, preferredRoute: .webRTC),
                webRTC: .init(
                    cloudflareConfigurationProvider: { _ in source.current },
                    signalingClientFactory: {
                        CloudflareRealtimeSignalingClient(
                            session: session, currentConfiguration: { source.current })
                    },
                    engineFactory: { engine })))
        })
    }

    private struct WorkerCallReply: Decodable, Sendable {
        let sessionId: String?
    }

    private func publishWorkerCall(
        _ client: InternetAccountClient, peerID: String, credential: CloudflareRealtimeConfiguration
    ) async throws -> String {
        let room = "api/rooms/" + String(repeating: "c", count: 64)
        let offer = "v=0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=mid:0\r\na=sctp-port:5000\r\n"
        let body = try JSONSerialization.data(withJSONObject: [
            "participantId": peerID, "offer": ["type": "offer", "sdp": offer]
        ])
        let joined: WorkerCallReply = try await client.sendJSON(
            origin: credential.workerURL, path: room + "/join", body: body, token: credential.accessToken)
        let path = room + "/sessions/" + (try #require(joined.sessionId))
        let _: WorkerCallReply = try await client.send(
            origin: credential.workerURL, path: path + "/publish", body: [:], token: credential.accessToken)
        return path
    }

    private func verifyWorkerCall(
        _ client: InternetAccountClient, session: String, peerID: String, credential: CloudflareRealtimeConfiguration
    ) async throws {
        let origin = credential.workerURL, token = credential.accessToken
        let pull = try JSONSerialization.data(withJSONObject: ["peerIds": [peerID]])
        let _: WorkerCallReply = try await client.sendJSON(
            origin: origin, path: session + "/pull", body: pull, token: token)
        let lease: WorkerCallReply = try await client.send(
            origin: origin, path: session + "/renew", body: [:], token: token)
        #expect(lease.sessionId == session.split(separator: "/").last.map(String.init))
        let _: WorkerCallReply = try await client.send(origin: origin, path: session, method: "DELETE", token: token)
    }
}
/// Keeps the App adapter, RTC signaling and local Worker in the same trial.
nonisolated private final class WorkerJoinEngine: NativeWebRTCEngine, @unchecked Sendable {
    private let answerReceived = Mutex(false)
    var receivedAnswer: Bool { answerReceived.withLock { $0 } }

    override var isAvailable: Bool { true }

    override func configureIceServers(_ servers: [WebRTCIceServer]) async -> Bool {
        !servers.isEmpty
    }

    override func makeOffer(for peerID: PeerID) async -> WebRTCSessionDescription? {
        let sdp = "v=0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=mid:0\r\na=sctp-port:5000\r\n"
        return .init(kind: .offer, sdp: sdp)
    }

    override func acceptAnswer(_ answer: WebRTCSessionDescription, from peerID: PeerID) async -> Bool {
        guard !answer.sdp.isEmpty else { return false }
        answerReceived.withLock { $0 = true }
        return true
    }
}
#endif
