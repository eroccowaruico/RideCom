import CryptoKit
import Foundation
import RTC
import Testing
@testable import RideIntercom

extension InternetAccountTests {
    @Test(arguments: [false, true], [false, true])
    func memberMismatchReRegistersWithoutUsingTheOldCredential(
        retired: Bool, initiallyUnreadable: Bool
    ) async throws {
        let account = AccountFixture()
        let fixture = InternetAccountTestFixture()
        defer { account.remove(); fixture.remove() }
        _ = try completeOrdinarySignIn(account.session)
        let origin = try #require(URL(string: "https://account.test"))
        let store = InternetConnectionSettingsStore(keychain: fixture.keychain, namespace: fixture.namespace,
                                                    fixedWorkerOrigin: origin)
        try fixture.saveDeviceID(fixture.deviceID)
        let original = try expiredRegistrationIdentity(fixture, origin: origin)
        let oldToken = fixture.credential.accessToken
        try store.save(url: origin.absoluteString, token: oldToken, identity: original)
        if retired { try store.finishRevocation(#require(try store.retireAppleCredential())) }
        let before = fixture.keychain.values
        if initiallyUnreadable { fixture.keychain.deniedReadAccount = "identity-key" }
        let harness = AppTestSupport.makeHarness(accountSession: account.session, internetSettingsStore: store,
                                                 localMemberID: "member-fixture")
        let model = harness.viewModel
        defer { model.disconnect() }
        let session = AccountHTTPStub.makeSession(deviceID: fixture.deviceID)
        model.automaticInternetEnrollment.client = .init(session: session)
        let access = account.session.accessID
        if initiallyUnreadable {
            #expect(model.internetCredentialState == .unreadable)
            #expect(fixture.keychain.values == before)
            #expect(AccountHTTPStub.requests.isEmpty)
            fixture.keychain.deniedReadAccount = nil
            model.reconcileAutomaticInternetEnrollment(executionOpportunity: true)
        }
        try #require(model.internetCredentialState == .missing)
        #expect(model.localAccountPrincipal == nil)
        #expect(try store.load() == nil)
        #expect(try store.pendingRevocation() == nil)
        #expect(fixture.keychain.values == before)

        model.setRTCTransportRoutes([.webRTC])
        model.groupDeliveryNetworkPathChanged(isAvailable: true)
        try await #require(model.automaticInternetEnrollment.task).value
        let verified = try #require(try store.loadIdentity(memberID: "member-fixture"))
        #expect(verified.userID == original.userID)
        #expect(verified.deviceID == original.deviceID && verified.deviceKey == original.deviceKey)
        #expect(account.session.accessID == access && model.hasInternetCredentials)
        #expect(AccountHTTPStub.requests.map { $0.url?.path } ==
            ["/api/auth/apple/challenge", "/api/auth/apple/session", "/api/auth/identity"])
        #expect(AccountHTTPStub.requests.allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") != "Bearer " + oldToken
        })
        let untouched = fixture.keychain.values.filter { !$0.key.hasSuffix(".InternetConnectioncurrent") }
        #expect(untouched == before.filter { !$0.key.hasSuffix(".InternetConnectioncurrent") })
    }

    private func expiredRegistrationIdentity(
        _ fixture: InternetAccountTestFixture, origin: URL
    ) throws -> VerifiedDeviceIdentity {
        let issued = Date().addingTimeInterval(-1_200)
        let deviceKey = IdentityEncoding.encode(try fixture.signingKey.publicKey.x963Representation)
        let certificate = try testIdentityCertificate(
            deviceID: fixture.deviceID, memberID: "former-member", deviceKey: deviceKey,
            origin: origin.absoluteString, now: issued)
        let original = try certificate.verify(origin: origin, trustedIssuerKey: certificate.issuerKey, now: issued)
        #expect(throws: DeviceIdentityCertificate.Failure.self) {
            try certificate.verify(origin: origin, trustedIssuerKey: certificate.issuerKey)
        }
        return original
    }

    @Test func aDamagedCertificateDoesNotTriggerRegistrationForAMemberMismatch() throws {
        let account = AccountFixture()
        let fixture = InternetAccountTestFixture()
        defer { account.remove(); fixture.remove() }
        _ = try completeOrdinarySignIn(account.session)
        let origin = try #require(URL(string: "https://account.test"))
        let store = InternetConnectionSettingsStore(keychain: fixture.keychain, namespace: fixture.namespace,
                                                    fixedWorkerOrigin: origin)
        try fixture.saveDeviceID(fixture.deviceID)
        try store.save(url: origin.absoluteString, token: fixture.credential.accessToken,
                       identity: fixture.identity(memberID: "former-member"))
        let service = fixture.namespace + ".InternetConnection"
        let raw = try #require(try fixture.keychain.secret(service: service, account: "current"))
        var saved = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        var proof = try #require(saved["identity"] as? [String: String])
        let certificate = try #require(proof["certificate"])
        let parts = certificate.split(separator: ".")
        proof["certificate"] = parts.prefix(2).joined(separator: ".") + "." +
            IdentityEncoding.encode(Data(repeating: 0, count: 64))
        saved["identity"] = proof
        let data = try JSONSerialization.data(withJSONObject: saved)
        let damaged = try #require(String(data: data, encoding: .utf8))
        try fixture.keychain.saveSecret(damaged, service: service, account: "current")
        let before = fixture.keychain.values
        let harness = AppTestSupport.makeHarness(accountSession: account.session, internetSettingsStore: store,
                                                 localMemberID: "member-fixture")
        let model = harness.viewModel
        defer { model.disconnect() }
        let session = AccountHTTPStub.makeSession(deviceID: fixture.deviceID)
        model.automaticInternetEnrollment.client = .init(session: session)
        model.setRTCTransportRoutes([.webRTC])
        model.groupDeliveryNetworkPathChanged(isAvailable: true)
        #expect(model.internetCredentialState == .unreadable)
        #expect(model.automaticInternetEnrollment.task == nil && AccountHTTPStub.requests.isEmpty)
        #expect(fixture.keychain.values == before)
    }

    enum ServiceCheckOutcome: CaseIterable {
        case idleRejection, activeRejection, unavailable

        var status: Int { self == .unavailable ? 503 : 401 }
    }

    @Test(arguments: ServiceCheckOutcome.allCases)
    func statusCheckRecoversOnlyTheIdleRejectedCredential(outcome: ServiceCheckOutcome) async throws {
        let account = AccountFixture()
        let fixture = InternetAccountTestFixture()
        defer { account.remove(); fixture.remove() }
        _ = try completeOrdinarySignIn(account.session)
        let harness = try makeAutomaticEnrollmentHarness(account.session, fixture: fixture)
        let model = harness.viewModel
        defer { model.disconnect() }
        let session = AccountHTTPStub.makeSession(deviceID: fixture.deviceID)
        model.automaticInternetEnrollment.client = .init(session: session)
        let old = "fixture-rejected"
        try model.saveInternetConnection(url: "https://account.test", token: old)
        model.setRTCTransportRoutes([.webRTC])
        model.groupDeliveryNetworkPathChanged(isAvailable: true)
        let before = try #require(try model.internetSettingsStore.load())
        if outcome == .activeRejection {
            let group = try #require(model.groups.first)
            try #require(model.startCall(to: .group(group.id), accountAccessID: model.accountAccessID))
            let peer = try #require(group.members.first { $0.id != model.localMemberIdentity.memberID })
            harness.callSession.authenticate([peer.id], route: .webRTC)
            #expect(model.setCallMuted(true, for: model.currentCallReference))
        }
        let call = model.currentCallReference
        let deadline = model.callDisconnectDeadline
        let disconnects = harness.callSession.disconnectCallCount
        let peers = model.authenticatedPeerIDs
        AccountHTTPStub.respond(status: outcome.status, path: "/api/status")

        await model.checkInternetService(session: session)

        let result = try #require(model.internetServiceCheckResult)
        #expect(result.outcome == (outcome == .unavailable ? .failed : .rejected))
        if outcome == .idleRejection {
            let enrollment = try #require(model.automaticInternetEnrollment.task)
            await enrollment.value
            #expect(model.hasInternetCredentials)
            #expect(try model.internetSettingsStore.load()?.accessToken != old)
            #expect(model.internetServiceCheckResult?.statusIdentifier == result.statusIdentifier)
            #expect(AccountHTTPStub.requests.map { $0.url?.lastPathComponent }
                == ["status", "challenge", "session", "identity"])
            AccountHTTPStub.respond(status: 200, path: "/api/status")
            await model.checkInternetService(session: session)
            #expect(model.internetServiceCheckResult?.outcome == .authorized)
            #expect(model.internetServiceCheckResult?.statusIdentifier != result.statusIdentifier)
        } else {
            #expect(model.automaticInternetEnrollment.task == nil)
            #expect(try model.internetSettingsStore.load() == before)
            #expect(AccountHTTPStub.requests.map { $0.url?.path } == ["/api/status"])
            #expect(model.currentCallReference == call && model.callDisconnectDeadline == deadline)
            #expect(model.authenticatedPeerIDs == peers && harness.callSession.disconnectCallCount == disconnects)
            if outcome == .activeRejection { #expect(model.isMuted) }
        }
    }
}
