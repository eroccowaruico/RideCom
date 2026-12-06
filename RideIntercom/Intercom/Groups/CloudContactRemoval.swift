import CryptoKit
import Foundation

struct CloudContactRemoval: Codable, Equatable, Hashable {
    let scope: String
    let contactGeneration: String

    var isValid: Bool { Self.isDigest(scope) && Self.isDigest(contactGeneration) }

    static func generation(owner: AccountPrincipal, peer: AccountPrincipal, registration: UUID) -> String {
        let material = ["ridecom.cloud-contact-removal.v1", owner.orderingKey, peer.orderingKey,
                        registration.uuidString.lowercased()].joined(separator: "|")
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

extension GroupSnapshot {
    func cloudContactGeneration(for user: SavedUser, memberID: String, owner: AccountPrincipal,
                                publicKey: String) -> String? {
        guard let peer = user.principal,
              let registration = cloudContactRegistration(for: user, memberID: memberID, owner: owner,
                                                          publicKey: publicKey) else { return nil }
        return CloudContactRemoval.generation(owner: owner, peer: peer, registration: registration)
    }

    func cloudContactRegistration(for user: SavedUser, memberID: String, owner: AccountPrincipal,
                                  publicKey: String) -> UUID? {
        guard let peer = user.principal, owner != peer, owner.issuer == peer.issuer,
              user.memberIDs.count == 1, let peerID = user.memberIDs.first, let peerKey = user.deviceKeys?[peerID]
        else { return nil }
        let pair = AccountCallPair(owner, peer)
        guard let group = groups.first(where: { $0.id == pair.id && $0.kind == .direct && $0.accountPair == pair }),
              group.accountDevices[memberID] == .init(principal: owner, publicKey: publicKey),
              group.accountDevices[peerID] == .init(principal: peer, publicKey: peerKey),
              group.members.count == 2, !group.excludesMember(memberID, principal: owner),
              !group.excludesMember(peerID, principal: peer)
        else { return nil }
        let deviceCallID = IntercomGroup.directCallID(memberIDs: [memberID, peerID])
        if let deviceCall = groups.first(where: { $0.id == deviceCallID }),
           let current = deviceCall.contactRegistration {
            guard current.isConfirmed, deviceCall.kind == .direct, deviceCall.accountPair == nil,
                  Set(deviceCall.members.map(\.id)) == [memberID, peerID] else { return nil }
            return current.receiptID
        }
        return group.restoredContactRegistrationID
    }
}

extension GroupRepository {
    func applyCloudContactRemovals(_ removals: Set<String>, as signer: DeviceIdentitySigner, now: Date,
                                   beforeRemoving: (UUID) throws -> Void) throws -> Set<UUID>? {
        guard let owner = signer.principal, localMemberID == signer.memberID else {
            throw GroupStorageError.identityConflict
        }
        guard !removals.isEmpty, let current = writableSnapshot, let user = current.users.first(where: {
            guard let generation = current.cloudContactGeneration(
                for: $0, memberID: signer.memberID, owner: owner, publicKey: signer.publicKey) else { return false }
            return removals.contains(generation)
        }) else { return nil }
        return try removeUser(user, from: current, owner: owner, now: now) { _, _ in
            try beforeRemoving(user.id)
        }
    }
}
