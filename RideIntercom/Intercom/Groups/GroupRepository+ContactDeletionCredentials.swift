import Foundation

struct ContactDeletionCredential {
    let call: ContactDeletionCall
    let secret: String

    init(call: ContactDeletionCall, callSecret: String) {
        self.call = call
        secret = call.deletionSecret(from: callSecret)
    }
}

extension GroupRepository {
    func contactDeletionCall(for user: SavedUser, signer: DeviceIdentitySigner, owner: AccountPrincipal?)
        -> ContactDeletionCall? {
        guard let snapshot = writableSnapshot else { return nil }
        return contactDeletionCall(for: user, signer: signer, owner: owner, in: snapshot)
    }

    func contactDeletionCredentials(for user: SavedUser, signer: DeviceIdentitySigner, owner: AccountPrincipal?) throws
        -> [ContactDeletionCredential] {
        guard let snapshot = writableSnapshot else { throw IntercomGroupError.storageUnavailable }
        guard snapshot.users.contains(user) else { return [] }
        return try withCurrentSnapshot(snapshot) {
            try contactDeletionCredentials(for: user, signer: signer, owner: owner, in: snapshot)
        }
    }

    // This overload is used only with the repository lock already held.
    func contactDeletionCredentials(for user: SavedUser, signer: DeviceIdentitySigner, owner: AccountPrincipal?,
                                    in snapshot: GroupSnapshot) throws -> [ContactDeletionCredential] {
        guard let primary = contactDeletionCall(for: user, signer: signer, owner: owner, in: snapshot),
              let record = snapshot.groups.first(where: { $0.id == primary.id }),
              let reference = record.credentialReference, let raw = try credentialSecret(reference: reference)
        else { return [] }
        let credential = ContactDeletionCredential(call: primary, callSecret: raw)
        let alternate = equivalentContactDeletionCall(primary, raw: raw, signer: signer, owner: owner, in: snapshot)
        return [credential] + (alternate.map { [ContactDeletionCredential(call: $0, callSecret: raw)] } ?? [])
    }

    private func contactDeletionCall(for user: SavedUser, signer: DeviceIdentitySigner, owner: AccountPrincipal?,
                                     in snapshot: GroupSnapshot) -> ContactDeletionCall? {
        guard signer.memberID == localMemberID, user.memberIDs.count == 1, let memberID = user.memberIDs.first,
              memberID != signer.memberID, let key = user.deviceKeys?[memberID] else { return nil }
        let deviceCall = ContactDeletionCall(
            id: IntercomGroup.directCallID(memberIDs: [signer.memberID, memberID]),
            memberID: memberID, deviceKey: key, principal: user.principal, isAccountCall: false)
        if let call = snapshot.groups.first(where: { $0.id == deviceCall.id }) {
            // A missing key never changes which saved record controls deletion.
            guard call.kind == .direct, call.accountPair == nil else { return nil }
            return deviceCall
        }
        return accountContactDeletionCall(for: deviceCall, signer: signer, owner: owner, in: snapshot)
    }

    private func accountContactDeletionCall(for peer: ContactDeletionCall, signer: DeviceIdentitySigner,
                                            owner: AccountPrincipal?, in snapshot: GroupSnapshot)
        -> ContactDeletionCall? {
        guard let owner, let principal = peer.principal, owner != principal, owner.issuer == principal.issuer
        else { return nil }
        let pair = AccountCallPair(owner, principal)
        guard let call = snapshot.groups.first(where: { $0.id == pair.id }),
              call.kind == .direct, call.accountPair == pair,
              Set(call.members.map(\.id)) == [signer.memberID, peer.memberID],
              call.accountDevices[signer.memberID] == .init(principal: owner, publicKey: signer.publicKey),
              call.accountDevices[peer.memberID] == .init(principal: principal, publicKey: peer.deviceKey)
        else { return nil }
        return .init(id: pair.id, memberID: peer.memberID, deviceKey: peer.deviceKey,
                     principal: principal, isAccountCall: true)
    }

    private func equivalentContactDeletionCall(_ primary: ContactDeletionCall, raw: String,
                                               signer: DeviceIdentitySigner, owner: AccountPrincipal?,
                                               in snapshot: GroupSnapshot) -> ContactDeletionCall? {
        guard let account = accountContactDeletionCall(for: primary, signer: signer, owner: owner, in: snapshot),
              let derived = try? signer.accountDirectCallSecret(
                  peerMemberID: primary.memberID, peerPublicKey: primary.deviceKey, callID: account.id),
              raw == derived else { return nil }
        if primary.isAccountCall {
            let id = IntercomGroup.directCallID(memberIDs: [signer.memberID, primary.memberID])
            return .init(id: id, memberID: primary.memberID, deviceKey: primary.deviceKey,
                         principal: primary.principal, isAccountCall: false)
        }
        // People registration owns its own key, even while its acknowledgement is pending.
        guard snapshot.groups.first(where: { $0.id == primary.id })?.contactRegistration == nil,
              let reference = snapshot.groups.first(where: { $0.id == account.id })?.credentialReference,
              (try? credentialSecret(reference: reference)) == derived else { return nil }
        return account
    }
}
