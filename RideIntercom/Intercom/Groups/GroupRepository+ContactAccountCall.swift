import Foundation

struct StoredContactAccountCallOffer: Codable {
    let sourceReference: UUID
    let envelope: GroupInvitationEnvelope
}

struct ReceivedContactAccountCall {
    let group: IntercomGroup
    let credential: GroupAccessCredential
    let accepted: AcceptedDirectInvitation
    let inviterName: String
}

extension GroupRepository {
    func prepareContactAccountCallOffer(
        for verified: VerifiedDirectInvitation, signer: DeviceIdentitySigner, authority: DirectInvitationAuthority,
        displayName: String, now: TimeInterval
    ) -> StoredContactAccountCallOffer? {
        let receipt = verified.receipt, peer = verified.identity
        guard let invitation = receipt.invitation, invitation.contactBootstrap == true, now < invitation.expiresAt,
              let snapshot = writableSnapshot,
              snapshot.contactInvitations.contains(where: { $0.id == invitation.id && $0.isPendingOutgoing }),
              let sender = signer.principal, let recipient = peer.principal, sender != recipient,
              sender.issuer == recipient.issuer, signer.memberID == localMemberID,
              signer.publicKey == invitation.inviterDeviceKey else { return nil }
        let pair = AccountCallPair(sender, recipient)
        guard let group = snapshot.groups.first(where: { $0.id == pair.id && $0.accountPair == pair }),
              group.accountDevices[signer.memberID] == .init(principal: sender, publicKey: signer.publicKey),
              group.accountDevices[peer.memberID] == .init(principal: recipient, publicKey: peer.publicKey),
              let reference = group.credentialReference, let key = try? credential(for: pair.id),
              let token = try? GroupInviteToken.make(
                authority: authority, signer: signer, credential: key, groupName: group.name,
                inviterMemberID: signer.memberID, inviterDisplayName: displayName, recipientAccount: recipient,
                contactRegistrationIDs: [receipt.id], issuedAt: now, expiresAt: invitation.expiresAt),
              let envelope = try? GroupInvitationEnvelope.seal(
                token, sender: sender, recipient: .init(
                    principal: recipient, memberID: peer.memberID, encryptionKey: peer.publicKey),
                signer: signer, now: Date(timeIntervalSince1970: now), deliveryID: receipt.id) else { return nil }
        return .init(sourceReference: reference, envelope: envelope)
    }

    func contactAccountCallOfferForAcknowledgement(_ receipt: DirectInvitationReceipt, now: Date)
        -> GroupInvitationEnvelope? {
        guard let context = receipt.invitation, let snapshot = writableSnapshot,
              let offer = (try? contactInvitationPayload(context.id))?.accountCallOffer else { return nil }
        let envelope = offer.envelope
        let pair = AccountCallPair(envelope.sender, envelope.recipient)
        guard envelope.id == receipt.id, envelope.expiresAt > now.timeIntervalSince1970,
              envelope.senderMemberID == localMemberID, envelope.recipientMemberID == receipt.inviteeMemberID,
              envelope.recipientKey == receipt.inviteeDeviceKey,
              let group = snapshot.groups.first(where: { $0.id == pair.id && $0.accountPair == pair }),
              group.credentialReference == offer.sourceReference,
              snapshot.confirmedContactRegistration(localMemberID: envelope.senderMemberID,
                                                     peerMemberID: envelope.recipientMemberID) == receipt.id,
              (try? credential(for: pair.id)) != nil else { return nil }
        return envelope
    }

    func contactAccountCallToRestore(
        from receipt: DirectInvitationReceipt, receiver: (DeviceIdentitySigner, String), activeCallID: UUID?,
        trust: DeviceIdentityTrust?, now: Date
    ) -> ReceivedContactAccountCall? {
        let (signer, localName) = receiver
        guard let context = receipt.invitation, context.contactBootstrap == true,
              receipt.kind == .acknowledged, let envelope = receipt.contactAccountCallOffer,
              envelope.id == receipt.id, envelope.expiresAt == context.expiresAt,
              envelope.senderMemberID == context.inviterMemberID, envelope.proof?.publicKey == context.inviterDeviceKey,
              envelope.recipientMemberID == receipt.inviteeMemberID, envelope.recipientKey == receipt.inviteeDeviceKey,
              envelope.sourceRequestID == nil, let local = signer.principal, local == envelope.recipient,
              signer.memberID == localMemberID, let snapshot = writableSnapshot,
              snapshot.contactInvitations.contains(where: {
                  $0.id == context.id && $0.state == .pending && $0.direction == .incoming && $0.receiptID == receipt.id
              }),
              let contact = snapshot.users.first(where: {
                  $0.principal == envelope.sender && $0.isRegistered
                      && $0.deviceKeys?[envelope.senderMemberID] == context.inviterDeviceKey
              }) else { return nil }
        let pair = AccountCallPair(local, envelope.sender)
        guard activeCallID != pair.id, !snapshot.groups.contains(where: { $0.id == pair.id }),
              let token = try? envelope.open(recipient: signer, local: local, sender: contact, now: now),
              token.accountPair == pair, token.groupID == pair.id, token.recipientAccount == local,
              let accepted = try? token.accept(
                signer: signer, displayName: localName, trust: trust, now: now.timeIntervalSince1970),
              accepted.contactRegistrationIDs == [receipt.id],
              let group = try? restoredContactCall(
                pair: pair, localName: localName, signer: signer, contact: contact, sender: accepted.inviter)
        else { return nil }
        let restored = ReceivedContactAccountCall(
            group: group, credential: .init(groupID: pair.id, secret: token.groupSecret),
            accepted: accepted, inviterName: inviterName(for: token))
        return validatedContactAccountCall(restored, enclosing: receipt, in: snapshot)
    }

    private func validatedContactAccountCall(
        _ restored: ReceivedContactAccountCall, enclosing receipt: DirectInvitationReceipt, in snapshot: GroupSnapshot
    ) -> ReceivedContactAccountCall? {
        let id = IntercomGroup.directCallID(memberIDs: [receipt.inviterMemberID, receipt.inviteeMemberID])
        guard let index = snapshot.groups.firstIndex(where: { $0.id == id }),
              snapshot.groups[index].contactRegistration?.receiptID == receipt.id else { return nil }
        // Test the normal import rules against the same People generation as
        // the atomic save, without preventing the basic registration on failure.
        var confirmed = snapshot
        confirmed.groups[index].contactRegistration?.isConfirmed = true
        do {
            try storeContactAccountCall(restored, in: &confirmed)
            return restored
        } catch { return nil }
    }

    private func restoredContactCall(
        pair: AccountCallPair, localName: String, signer: DeviceIdentitySigner, contact: SavedUser,
        sender: VerifiedDeviceProof
    ) throws -> IntercomGroup {
        guard let principal = contact.principal, let local = signer.principal else {
            throw GroupStorageError.identityConflict
        }
        var members: [GroupMember] = [.init(id: signer.memberID, displayName: localName)]
        var devices: [String: AccountDeviceBinding] = [
            signer.memberID: .init(principal: local, publicKey: signer.publicKey)
        ]
        let ordered = [sender.memberID] + contact.memberIDs.filter { $0 != sender.memberID }.sorted()
        for id in ordered.prefix(IntercomGroup.maximumMemberCount - 1) {
            guard let key = contact.deviceKeys?[id] else {
                throw GroupStorageError.identityConflict
            }
            members.append(.init(id: id, displayName: contact.displayName, localName: contact.localName))
            devices[id] = .init(principal: principal, publicKey: key)
        }
        return try IntercomGroup(id: pair.id, name: "Direct Call", members: members, kind: .direct,
                                 accountPair: pair, accountDevices: devices)
    }

    func storeContactAccountCall(_ restored: ReceivedContactAccountCall?, in snapshot: inout GroupSnapshot) throws {
        guard let restored else { return }
        guard !snapshot.groups.contains(where: { $0.id == restored.group.id }) else {
            throw GroupStorageError.identityConflict
        }
        let index = snapshot.groups.count
        snapshot.groups.append(.init(restored.group))
        try storeAcceptedInvitation(restored.accepted, inviterName: restored.inviterName, in: &snapshot)
        // The enclosing People acknowledgement already records delivery.
        snapshot.groups[index].pendingInvitation = nil
    }
}
