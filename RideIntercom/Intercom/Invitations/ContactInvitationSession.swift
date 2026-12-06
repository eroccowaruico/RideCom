import CryptoKit
import Foundation
import RTC

/// One control-only contact exchange. App call state, audio and persistence
/// remain owned by callers; an instance cannot be reused after stopping.
@MainActor
final class ContactInvitationSession {
    private let transport: ContactInvitationTransport
    private let authority: DirectInvitationAuthority
    private let signer: DeviceIdentitySigner
    private let name: String
    private let trust: DeviceIdentityTrust?
    private let now: () -> TimeInterval
    private let confirm: (VerifiedDeviceProof, String) throws -> Void
    private let confirmReceipt: ((VerifiedDirectInvitation) throws -> Void)?
    private let makeAcknowledgement: ((DirectInvitationReceipt) throws -> DirectInvitationReceipt)?
    private let acknowledged: ((DirectInvitationReceipt, VerifiedDeviceProof) throws -> Void)?
    private var issued: GroupInviteToken?
    private var received: (token: GroupInviteToken, accepted: AcceptedDirectInvitation)?
    private var boundReceipt: DirectInvitationReceipt?
    private var peers: Set<String> = []
    private(set) var isStopped = false
    private(set) var isConfirmed = false
    private(set) var isAcknowledged = false
    private(set) var failure: Error?
    var canContinueDuringCall: Bool { transport.hasLocalChannel }
    /// The person this exchange registered, once both sides have saved each other: the invitee after the
    /// inviter bound their receipt, the inviter after their acknowledgement arrived.
    private(set) var registeredPeerID: String?
    /// The registered person is the only one connected: now, and again whenever they reconnect.
    var onRegisteredPeerAlone: ((String) -> Void)?
    /// A notification permission from the registered person, while they are the only one connected.
    var onNotificationPermission: ((String, ApplicationDataMessage) -> Void)?

    init(transport: CallSession? = nil, authority: DirectInvitationAuthority, signer: DeviceIdentitySigner,
         displayName: String, trust: DeviceIdentityTrust? = nil,
         routes: Set<RTC.RouteKind> = AppRTCTransportRoutePolicy.supportedRoutes,
         internetConfiguration: RTC.CloudflareRealtimeConfiguration? = nil,
         now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 },
         confirmReceipt: ((VerifiedDirectInvitation) throws -> Void)? = nil,
         makeAcknowledgement: ((DirectInvitationReceipt) throws -> DirectInvitationReceipt)? = nil,
         acknowledged: ((DirectInvitationReceipt, VerifiedDeviceProof) throws -> Void)? = nil,
         confirm: @escaping (VerifiedDeviceProof, String) throws -> Void) {
        self.transport = ContactInvitationTransport(memberID: signer.memberID, routes: routes,
            internetConfiguration: internetConfiguration, injectedSession: transport)
        self.authority = authority; self.signer = signer
        self.confirmReceipt = confirmReceipt; self.acknowledged = acknowledged
        self.makeAcknowledgement = makeAcknowledgement
        self.name = displayName; self.trust = trust; self.now = now; self.confirm = confirm
        self.transport.onEvent = { [weak self] event in self?.receive(event) }
    }

    func issue() throws -> URL {
        guard !isStopped, issued == nil, received == nil else { throw GroupInviteTokenError.incompatibleCall }
        let token = try Self.makeToken(authority: authority, signer: signer, displayName: name, now: now())
        issued = token
        try transport.start(token, displayName: name)
        return try GroupInviteTokenCodec.joinURL(for: token, contactBootstrap: true)
    }

    static func makeToken(
        authority: DirectInvitationAuthority, signer: DeviceIdentitySigner,
        displayName: String, now: TimeInterval, invitedGroup: ContactGroupInvitation? = nil
    ) throws -> GroupInviteToken {
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
        return try GroupInviteToken.make(authority: authority, signer: signer,
            credential: .init(groupID: UUID(), secret: secret), groupName: "Contact Invitation",
            inviterMemberID: signer.memberID, inviterDisplayName: displayName, contactBootstrap: true,
            invitedGroup: invitedGroup, issuedAt: now)
    }

    /// Restores an account-owned checkpoint after its registration was committed.
    /// It never calls the recipient registration callback again.
    func restore(_ payload: ContactInvitationPayload) throws {
        guard !isStopped, issued == nil, received == nil else { throw GroupInviteTokenError.incompatibleCall }
        let token = payload.token
        try token.validate(contactBootstrap: true)
        guard !token.isExpired(now: now()), token.verifySignature() else { throw GroupInviteTokenError.expired }
        if token.inviterMemberID == signer.memberID {
            guard token.identityProof?.publicKey == signer.publicKey else { throw GroupStorageError.identityConflict }
            if let receipt = payload.receipt {
                guard receipt.invitation == token.directInvitation?.context,
                    try authority.verify(receipt, trust: trust, now: now()) != nil
                else { throw GroupStorageError.identityConflict }
                boundReceipt = receipt
                isConfirmed = true
                registeredPeerID = receipt.inviteeMemberID
            }
            issued = token
        } else {
            let accepted = try token.accept(signer: signer, displayName: payload.receipt?.displayName ?? name,
                                            trust: trust, now: now(), contactBootstrap: true)
            guard let receipt = payload.receipt, receipt.id == accepted.receipt.id,
                  receipt.inviteeDeviceKey == signer.publicKey,
                  receipt.proof == accepted.receipt.proof else { throw GroupStorageError.identityConflict }
            received = (token, accepted)
            isConfirmed = true
        }
        try transport.start(token, displayName: name)
    }

    func accept(_ url: URL) throws {
        guard !isStopped, issued == nil, received == nil else { throw GroupInviteTokenError.incompatibleCall }
        let token = try GroupInviteTokenCodec.decodeJoinURL(url, contactBootstrap: true)
        let acceptance = try token.accept(
            signer: signer, displayName: name, trust: trust, now: now(), contactBootstrap: true)
        try confirm(acceptance.inviter, token.inviterDisplayName ?? "Inviter")
        received = (token, acceptance)
        isConfirmed = true
        try transport.start(token, displayName: name)
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        transport.stop()
        issued = nil; received = nil; boundReceipt = nil; peers = []
    }

    func stopCallRoute() { transport.stopCallRoute() }

    private var registeredPeerIsAlone: Bool { registeredPeerID.map { peers == [$0] } ?? false }
    private func announceRegisteredPeer() {
        if !isStopped, registeredPeerIsAlone, let registeredPeerID { onRegisteredPeerAlone?(registeredPeerID) }
    }

    /// Application data reaches everyone in the rendezvous, and an invitation link may have been passed
    /// on. A personal permission is sent only while the registered person is the only one connected.
    @discardableResult
    func sendNotificationPermission(
        _ payload: Data, namespace: String = CallNotificationPermissionMessage.namespace
    ) -> Bool {
        guard !isStopped, registeredPeerIsAlone, payload.count <= 8192,
            [CallNotificationPermissionMessage.namespace, CallNotificationPermissionMessage.groupNamespace]
                .contains(namespace)
        else { return false }
        transport.send(.init(namespace: namespace, payload: payload))
        return true
    }

    /// Retry uses the same signed receipt. No media lifecycle is involved.
    func retry() {
        guard !isStopped, let pending = received, !pending.token.isExpired(now: now()),
              peers.contains(pending.token.inviterMemberID), !isAcknowledged else { return }
        send(pending.accepted.receipt)
    }

    private func send(_ receipt: DirectInvitationReceipt) {
        guard let payload = try? JSONEncoder().encode(receipt) else { return }
        transport.send(.init(namespace: DirectInvitationReceipt.namespace, payload: payload))
    }

    private func receive(_ event: ContactInvitationTransport.Event) {
        guard !isStopped else { return }
        do {
            switch event {
            case .members(let members):
                peers = members
                retry()
                announceRegisteredPeer()
            case .message(let peer, let message):
                try receiveMessage(from: peer, message: message)
            }
        } catch { failure = error }
    }

    private func receiveMessage(from peer: String, message: ApplicationDataMessage) throws {
        if [
            CallNotificationPermissionMessage.namespace,
            CallNotificationPermissionMessage.groupNamespace
        ].contains(message.namespace) {
            if registeredPeerIsAlone, peer == registeredPeerID, message.payload.count <= 8192 {
                onNotificationPermission?(peer, message)
            }
            return
        }
        guard message.namespace == DirectInvitationReceipt.namespace, message.payload.count <= 8192,
            peers.contains(peer),
            let receipt = message.decodedPayload(DirectInvitationReceipt.self, from: peer),
              receipt.invitation?.contactBootstrap == true else { return }
        if let issued {
            guard !issued.isExpired(now: now()), receipt.kind == .accepted,
                  receipt.invitation == issued.directInvitation?.context,
                  receipt.inviterMemberID == signer.memberID, receipt.inviteeMemberID == peer,
                  let verified = try authority.verify(receipt, trust: trust, now: now()) else { return }
            if let boundReceipt {
                guard boundReceipt.id == receipt.id,
                    boundReceipt.inviteeDeviceKey == receipt.inviteeDeviceKey
                else { return }
            } else {
                if let confirmReceipt {
                    try confirmReceipt(verified)
                } else {
                    try confirm(verified.identity, receipt.displayName)
                }
                boundReceipt = receipt
                isConfirmed = true
                registeredPeerID = peer
            }
            send(try makeAcknowledgement?(receipt) ?? receipt.acknowledged(by: signer))
            failure = nil
            announceRegisteredPeer()
        } else if let pending = received {
            guard !pending.token.isExpired(now: now()), receipt.kind == .acknowledged,
                  peer == pending.token.inviterMemberID, !isAcknowledged,
                  let proof = receipt.acknowledgementProof,
                  proof.publicKey == pending.accepted.inviter.publicKey else { return }
            let invitee = try receipt.verifyAcknowledgement(of: pending.accepted.receipt, trust: trust, now: now())
            try acknowledged?(receipt, invitee)
            isAcknowledged = true
            registeredPeerID = peer
            failure = nil
            announceRegisteredPeer()
        }
    }
}
