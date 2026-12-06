import AuthenticationServices
import CryptoKit
import Foundation
import RTC
import XCTest
@testable import RideIntercom

@MainActor
enum AudioE2ESavedContact {
    static func store(for run: AudioE2ENetworkRun, in repository: GroupRepository,
                      keychain: FixtureKeychain, namespace: String) throws {
        try store(for: run, role: run.role, in: repository, keychain: keychain, namespace: namespace)
    }

    private static func store(for run: AudioE2ENetworkRun, role: String, in repository: GroupRepository,
                              keychain: FixtureKeychain, namespace: String) throws {
        let memberID = run.memberID(for: role)
        let remoteRole = role == "a" ? "b" : "a", remoteID = run.memberID(for: remoteRole)
        let local = try fixtureKey(run: run.identifier, memberID: memberID)
        let remote = try fixtureKey(run: run.identifier, memberID: remoteID)
        keychain.saveSecret(local.rawRepresentation.base64EncodedString(),
                            service: namespace + ".InternetConnection", account: "identity-key")
        _ = try repository.load(localMemberID: memberID)
        let localPublicKey = IdentityEncoding.encode(local.publicKey.x963Representation)
        let remotePublicKey = IdentityEncoding.encode(remote.publicKey.x963Representation)
        let pair = run.invitationPair
        let remotePrincipal = pair == nil ? nil : run.invitationPrincipal(for: remoteRole)
        var devices: [String: AccountDeviceBinding] = [:]
        if let remotePrincipal {
            devices[memberID] = .init(principal: run.invitationPrincipal(for: role), publicKey: localPublicKey)
            devices[remoteID] = .init(principal: remotePrincipal, publicKey: remotePublicKey)
        }
        let group = try IntercomGroup(id: run.groupID, name: "Direct Call", members: [
            .init(id: memberID, displayName: "Audio E2E \(role)"),
            .init(id: remoteID, displayName: "Audio E2E peer")
        ], kind: .direct, accountPair: pair, accountDevices: devices)
        let contact = SavedUser(displayName: "Audio E2E peer", memberIDs: [remoteID],
                                deviceKeys: [remoteID: remotePublicKey], principal: remotePrincipal)
        try repository.update([group], credential: .init(groupID: group.id, secret: run.groupSecret), users: [contact])
    }

    static func certify(run: AudioE2ENetworkRun, role: String, settings: InternetConnectionSettingsStore) throws {
        let principal = run.invitationPrincipal(for: role)
        let origin = try XCTUnwrap(URL(string: principal.issuer))
        let key = try settings.deviceSigningKey()
        let now = floor(Date().timeIntervalSince1970)
        let claims: [String: Any] = [
            "iss": principal.issuer, "sub": principal.userID, "aud": "rideintercom-peer",
            "deviceID": try settings.accountDeviceID(), "memberID": run.memberID(for: role),
            "deviceKey": IdentityEncoding.encode(key.publicKey.x963Representation), "iat": now, "exp": now + 600
        ]
        let issuer = try fixtureKey(run: run.identifier, memberID: "loopback-issuer")
        let header = IdentityEncoding.encode(Data(#"{"alg":"ES256","typ":"rideintercom-device+jwt"}"#.utf8))
        let payload = IdentityEncoding.encode(try JSONSerialization.data(withJSONObject: claims))
        let signed = header + "." + payload
        let signature = try issuer.signature(for: Data(signed.utf8))
        let certificate = DeviceIdentityCertificate(
            certificate: signed + "." + IdentityEncoding.encode(signature.rawRepresentation),
            issuerKey: IdentityEncoding.encode(issuer.publicKey.x963Representation))
        let identity = try certificate.verify(origin: origin, trustedIssuerKey: certificate.issuerKey)
        try settings.save(url: origin.absoluteString, token: run.initialInternetToken, identity: identity)
    }

    // A local signer fixture models the same account and device key as endpoint a.
    // Only the real two endpoints start media; invitation URLs stay within this process.
    static func reaccept(run: AudioE2ENetworkRun, on receiver: IntercomViewModel) throws {
        let namespace = "RideIntercom.AudioE2E.\(run.identifier).inviter"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: namespace))
        let keychain = FixtureKeychain()
        let credentials = KeychainGroupCredentialStore(keychain: keychain, namespace: namespace)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(namespace)
        let repository = GroupRepository(store: FileGroupStore(directory: directory), credentials: credentials)
        defer {
            defaults.removePersistentDomain(forName: namespace)
            try? FileManager.default.removeItem(at: directory)
        }
        try store(for: run, role: "a", in: repository, keychain: keychain, namespace: namespace)
        let account = AppleAccountSession(
            keychain: keychain, defaults: defaults, namespace: namespace, credentialState: { _ in .authorized })
        let request = ASAuthorizationAppleIDProvider().createRequest()
        account.prepare(request)
        XCTAssertTrue(account.completeSignIn(userID: "audio-e2e-a", state: request.state, identityToken: nil))
        let settings = InternetConnectionSettingsStore(keychain: keychain, namespace: namespace)
        try certify(run: run, role: "a", settings: settings)
        let model = IntercomViewModel(
            accountSession: account, groupRepository: repository, appSettingsStore: UserDefaultsAppSettingsStore(
                defaults: defaults), internetSettingsStore: settings,
            localMemberIdentityStore: UserDefaultsLocalMemberIdentityStore(
                defaults: defaults, makeID: { run.memberID(for: "a") }, defaultDisplayName: { "Audio E2E a" }),
            invitationAuthority: DirectInvitationAuthority(keychain: keychain, namespace: namespace),
            requestMicrophoneAccess: { false })
        defer { model.disconnect() }
        try reaccept(run: run, from: model, on: receiver)
    }

    private static func reaccept(
        run: AudioE2ENetworkRun, from author: IntercomViewModel, on receiver: IntercomViewModel
    ) throws {
        receiver.allowsNearbyGroupDelivery = false
        author.allowsNearbyGroupDelivery = false
        let remote = try XCTUnwrap(author.savedRemoteUsers.first)
        XCTAssertTrue(author.selectUser(remote.id, connectIfIdle: false))
        let old = try XCTUnwrap(author.makeSelectedGroupInviteURL(expectedGroupID: run.groupID))
        try receiver.acceptInviteURL(old, connectIfIdle: false)
        let unopened = try XCTUnwrap(author.makeSelectedGroupInviteURL(expectedGroupID: run.groupID))
        let removed = try XCTUnwrap(receiver.savedRemoteUsers.first)
        XCTAssertTrue(receiver.removeSavedUser(removed.id))
        receiver.reloadSavedGroups()
        XCTAssertTrue(receiver.savedRemoteUsers.isEmpty)
        XCTAssertTrue(try receiver.groupRepository.credential(for: run.groupID) == nil)
        let reshared = try XCTUnwrap(author.makeSelectedGroupInviteURL(expectedGroupID: run.groupID))
        for link in [old, unopened, reshared] {
            XCTAssertThrowsError(try receiver.acceptInviteURL(link, connectIfIdle: false)) { error in
                XCTAssertEqual(error as? GroupInviteTokenError, .contactRegistrationRequired)
            }
        }

        try registerFromPeople(sender: receiver, recipient: author)
        let newInvitation = try XCTUnwrap(author.makeSelectedGroupInviteURL(expectedGroupID: run.groupID))
        XCTAssertTrue(newInvitation != old)
        try receiver.acceptInviteURL(newInvitation, connectIfIdle: false)
        let accepted = try XCTUnwrap(receiver.savedRemoteUsers.first)
        XCTAssertTrue(accepted.id != removed.id, "The new invitation saves a new contact")
        XCTAssertTrue(accepted.principal == run.invitationPrincipal(for: "a"),
                      "The accepted contact belongs to the expected account")
        XCTAssertNil(receiver.activeGroupID)
    }

    private static func registerFromPeople(sender: IntercomViewModel, recipient: IntercomViewModel) throws {
        sender.beginContactInvitationPresentation()
        guard case .person(let id) = sender.contactInvitationPresentation else {
            throw ContactInvitationError.unavailable
        }
        XCTAssertTrue(sender.saveContactPerson(id, name: "Audio E2E peer"))
        let share = try sender.prepareContactPersonShare(id, expectedAccountAccessID: sender.accountAccessID)
        defer { sender.stopContactInvitationSession(); recipient.stopContactInvitationSession() }
        try recipient.acceptContactInviteURL(share.url)
        let reply = try recipient.contactReplyURLForSharing(
            share.id, expectedAccountAccessID: recipient.accountAccessID)
        try sender.receiveContactReplyURL(reply)
        let confirmation = try sender.contactReplyURLForSharing(
            share.id, expectedAccountAccessID: sender.accountAccessID)
        try recipient.receiveContactReplyURL(confirmation)
    }

    static func start(for run: AudioE2ENetworkRun, in viewModel: IntercomViewModel) throws {
        XCTAssertEqual(viewModel.enabledRTCTransportRoutes, [.multipeer, .webRTC])
        XCTAssertEqual(viewModel.hasInternetCredentials, run.usesInternet && !run.delaysInternetRegistration)
        if !run.delaysInternetRegistration {
            viewModel.setRTCTransportRoute(run.usesInternet ? .multipeer : .webRTC, enabled: false)
        }
        XCTAssertEqual(viewModel.enabledRTCTransportRoutes, run.enabledRoutes)
        let contact = try XCTUnwrap(viewModel.savedRemoteUsers.first { $0.memberIDs == [run.otherMemberID] })
        XCTAssertEqual(viewModel.existingDirectCall(for: contact.id)?.id, run.groupID)
        XCTAssertNil(viewModel.activeGroupID)
        viewModel.openDestination(.user(contact.id))
        XCTAssertEqual(viewModel.activeGroupID, run.groupID)
    }

    // Both test processes derive fixture keys from their shared run identifier.
    private static func fixtureKey(run: String, memberID: String) throws -> P256.Signing.PrivateKey {
        var scalar = Data(SHA256.hash(data: Data("audio-e2e-fixture:\(run):\(memberID)".utf8)))
        scalar[0] &= 0x7f
        scalar[31] |= 1
        return try P256.Signing.PrivateKey(rawRepresentation: scalar)
    }
}
