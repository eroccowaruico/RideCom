import Foundation
import RTC

extension IntercomViewModel {
    /// Everyone starts as "You"; ask once after sign-in so people can tell each other apart.
    var needsDisplayNameChoice: Bool { !localMemberIdentity.hasChosenName }

    @discardableResult
    func setLocalDisplayName(_ value: String) -> Bool {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canStartCalls else { groupErrorMessage = groupStorageNotice; return false }
        guard IntercomGroup.isValidName(name) else { groupErrorMessage = "Enter a valid display name."; return false }
        localMemberIdentityStore.saveDisplayName(name)
        localMemberIdentity.displayName = name
        localMemberIdentity.hasChosenName = true
        applySavedUserNames()
        sendSharedDisplayName()
        groupErrorMessage = nil
        return true
    }

    func synchronizePeerProfiles(members: [RTC.CallMemberState]) {
        let representatives = currentRepresentativeProfiles
        let continuing = Set(members.compactMap { member -> String? in
            let id = member.peer.id.rawValue
            guard let state = representatives[id], state.verified != nil,
                  state.membershipID == member.membershipID else { return nil }
            return id
        })
        // The roster counts people; proof candidates count devices. Leave room
        // for two devices per remote person without evicting a valid representative.
        let isRegularGroup = groups.first(where: { $0.id == activeGroupID })?.kind == .group
        let candidateLimit = (IntercomGroup.maximumMemberCount - 1) * (isRegularGroup ? 2 : 1)
        let peers = Set(authenticatedPeerIDs.sorted { left, right in
            if continuing.contains(left) != continuing.contains(right) { return continuing.contains(left) }
            return left < right
        }.prefix(candidateLimit))
        var next: [String: PeerProfileState] = [:]
        for member in members where peers.contains(member.peer.id.rawValue) {
            let id = member.peer.id.rawValue
            if let retained = peerProfiles[id], retained.membershipID == member.membershipID {
                next[id] = retained
            } else {
                next[id] = PeerProfileState(membershipID: member.membershipID)
            }
        }
        updatePeerProfilesAfterDeparture(next)
    }

    func updatePeerProfilesAfterDeparture(_ next: [String: PeerProfileState]) {
        let lostMembership = peerProfiles.contains { id, state in
            next[id] == nil || next[id]?.membershipID != state.membershipID
        }
        guard lostMembership, let group = groups.first(where: { $0.id == activeGroupID }), group.kind == .group else {
            peerProfiles = next
            return
        }
        let departedPrincipals = Set(currentRepresentativeProfiles.compactMap { id, state -> AccountPrincipal? in
            guard next[id]?.membershipID != state.membershipID else { return nil }
            return group.accountDevices[id]?.principal
        })
        let previous = peerProfiles
        peerProfiles = next.mapValues { state in
            var updated = state
            if let verified = state.verified,
               !departedPrincipals.contains(where: { $0 == verified.identity.principal }) { return state }
            updated.verified = nil
            updated.mediaRepresentativeID = nil
            updated.callAccess = nil
            updated.challenge = UUID()
            updated.nextRequestAt = 0
            updated.requestInterval = 1
            return updated
        }
        for (id, state) in previous where state.mediaRepresentativeID != peerProfiles[id]?.mediaRepresentativeID {
            silenceRemotePeer(id, representedBy: state.mediaRepresentativeID)
        }
        sendPeerProfileChallenges()
    }

    /// Saved representatives count as conversation participants.
    func representativeProfiles(in profiles: [String: PeerProfileState]) -> [String: PeerProfileState] {
        guard let group = groups.first(where: { $0.id == activeGroupID }), group.kind == .group else { return profiles }
        let members = Set(group.members.map(\.id))
        return profiles.filter { id, state in
            guard members.contains(id), let verified = state.verified else { return false }
            guard let binding = group.accountDevices[id] else { return true }
            return binding.publicKey == verified.identity.publicKey
                && (verified.identity.principal == nil || verified.identity.principal == binding.principal)
        }
    }

    var currentRepresentativeProfiles: [String: PeerProfileState] { representativeProfiles(in: peerProfiles) }

    func mediaProfiles(in profiles: [String: PeerProfileState]) -> [String: PeerProfileState] {
        let representatives = representativeProfiles(in: profiles)
        guard let record = groupRepository.snapshot?.groups.first(where: { $0.id == activeGroupID }),
              record.kind == .group else { return representatives }
        let connected = Set(representatives.compactMap { id, state in state.membershipID == nil ? nil : id })
        let additional = profiles.filter { _, state in
            guard state.membershipID != nil, let identity = state.verified?.identity,
                  let representativeID = state.mediaRepresentativeID,
                  identity.principal != localAccountPrincipal else { return false }
            return record.connectedRepresentative(for: identity, retaining: connected) == representativeID
        }
        return representatives.merging(additional) { representative, _ in representative }
    }

    func mediaRepresentativeID(for peerID: String) -> String { peerProfiles[peerID]?.mediaRepresentativeID ?? peerID }

    static func admittedMemberships(in profiles: [String: PeerProfileState]) -> [RTC.PeerID: UUID] {
        profiles.reduce(into: [:]) { admitted, entry in
            if entry.value.verified != nil, let membership = entry.value.membershipID {
                admitted[.init(rawValue: entry.key)] = membership
            }
        }
    }

    var callAccessAdmittedMemberships: [RTC.PeerID: UUID] { admittedCallAccessMemberships(in: peerProfiles) }

    func admittedCallAccessMemberships(in profiles: [String: PeerProfileState]) -> [RTC.PeerID: UUID] {
        let admitted = mediaProfiles(in: profiles).filter {
            !enforceCallAccess
                || (callAccessState.isEstablished
                    && ($0.value.callAccess?.mediaReady == true || $0.value.callAccess?.isEstablished == true))
        }
        return canStartCalls ? Self.admittedMemberships(in: admitted) : [:]
    }

    func currentCallAudioPolicy() -> RTC.RTCAudioPolicy {
        var policy = currentAudioPipelineConfiguration().audioPolicy
        policy.peerPolicy = .admittedMemberships(callAccessAdmittedMemberships)
        return policy
    }

    func sendPeerProfileChallenges(now: TimeInterval = Date().timeIntervalSince1970) {
        guard canStartCalls, let groupID = activeGroupID else { return }
        for peerID in peerProfiles.keys.sorted() {
            guard var state = peerProfiles[peerID], state.verified == nil, now >= state.nextRequestAt else { continue }
            let challenge = PeerProfileChallenge(groupID: groupID, recipientMemberID: peerID, nonce: state.challenge)
            guard let payload = try? JSONEncoder().encode(challenge) else { continue }
            state.nextRequestAt = now + state.requestInterval
            state.requestInterval = min(60, state.requestInterval * 2)
            peerProfiles[peerID] = state
            callSession.sendApplicationData(.init(namespace: PeerProfileChallenge.namespace, payload: payload))
        }
    }

    func receivePeerProfileChallenge(
        peerID: String, message: ApplicationDataMessage, now: TimeInterval = Date().timeIntervalSince1970
    ) {
        guard canStartCalls, message.namespace == PeerProfileChallenge.namespace, message.payload.count <= 1024,
              authenticatedPeerIDs.contains(peerID), var state = peerProfiles[peerID],
              let challenge = message.decodedPayload(PeerProfileChallenge.self, from: peerID),
              challenge.groupID == activeGroupID, challenge.recipientMemberID == localMemberIdentity.memberID,
              now - state.lastResponseAt >= 1 else { return }
        state.remoteChallenge = challenge.nonce
        peerProfiles[peerID] = state
        sendSharedDisplayName(to: peerID, now: now)
        refreshCallAccess()
    }

    func sendSharedDisplayName() {
        for peerID in peerProfiles.keys.sorted() { sendSharedDisplayName(to: peerID) }
    }

    func invalidateStalePeerProfileResponses() {
        guard canStartCalls, activeGroupID != nil, peerProfiles.values.contains(where: { $0.response != nil }) else {
            return
        }
        let identity: VerifiedDeviceIdentity?
        do {
            identity = try internetSettingsStore.loadIdentity(memberID: localMemberIdentity.memberID)
        } catch {
            return
        }
        for peerID in peerProfiles.keys {
            guard let cached = peerProfiles[peerID]?.response,
                  let reply = try? JSONDecoder().decode(SharedDisplayName.self, from: cached),
                  reply.proof?.certificate != identity?.envelope else { continue }
            // The next reply keeps this membership's challenge, revision and rate limit.
            peerProfiles[peerID]?.response = nil
        }
    }

    private func sendSharedDisplayName(to peerID: String, now: TimeInterval = Date().timeIntervalSince1970) {
        guard canStartCalls, let groupID = activeGroupID, authenticatedPeerIDs.contains(peerID),
              var state = peerProfiles[peerID], let challenge = state.remoteChallenge else { return }
        // Cache duplicate challenge replies; peer retransmission must not cause
        // repeated Keychain reads, signatures or a reply loop.
        let cached = state.response.flatMap { try? JSONDecoder().decode(SharedDisplayName.self, from: $0) }
        let payload: Data
        if let response = state.response, cached?.challenge == challenge,
            state.responseName == localMemberIdentity.displayName {
            payload = response
        } else {
            guard state.responseRevision < UInt64.max,
                  let signer = try? internetSettingsStore.invitationSigner(memberID: localMemberIdentity.memberID),
                let value = try? SharedDisplayName.make(
                    challenge: .init(groupID: groupID, recipientMemberID: peerID, nonce: challenge),
                    revision: state.responseRevision + 1, displayName: localMemberIdentity.displayName,
                    signer: signer),
                  let data = try? JSONEncoder().encode(value) else { return }
            payload = data
            state.response = data; state.responseName = localMemberIdentity.displayName; state.responseRevision += 1
        }
        state.lastResponseAt = now
        peerProfiles[peerID] = state
        callSession.sendApplicationData(.init(namespace: SharedDisplayName.namespace, payload: payload))
    }

    func receiveSharedDisplayName(peerID: String, message: ApplicationDataMessage) {
        guard message.namespace == SharedDisplayName.namespace, message.payload.count <= 8192,
              authenticatedPeerIDs.contains(peerID), canEditSavedGroups, let groupID = activeGroupID,
              var state = peerProfiles[peerID],
              let value = message.decodedPayload(SharedDisplayName.self, from: peerID),
              value.revision > (state.verified?.revision ?? 0),
              let verified = try? value.verified(peerID: peerID, recipient: localMemberIdentity.memberID,
                groupID: groupID, challenge: state.challenge, trust: try? internetSettingsStore.identityTrust())
        else { return }
        if let previous = state.verified {
            guard previous.identity.publicKey == verified.identity.publicKey,
                  previous.identity.principal == nil || verified.identity.principal == nil
                    || previous.identity.principal == verified.identity.principal else { return }
        }
        do {
            guard verified.identity.principal == nil || verified.identity.principal != localAccountPrincipal else {
                return
            }
            let retaining = groups.first(where: { $0.id == groupID })?.kind == .group
                ? Set(currentRepresentativeProfiles.compactMap { id, state in state.membershipID == nil ? nil : id })
                    .union([peerID]) : Set(authenticatedPeerIDs)
            guard try groupRepository.receiveProfile(verified, connectedMemberIDs: retaining) else { return }
            refreshStoredAccountCall(groupID)
            state.verified = verified
            let group = groupRepository.snapshot?.groups.first { $0.id == groupID }
            state.mediaRepresentativeID = group?.connectedRepresentative(for: verified.identity, retaining: retaining)
            peerProfiles[peerID] = state
            refreshGroupStorageStatus()
            refreshCallAccess()
            recordEstablishedCall()
        } catch { reportGroupStorageError(error) }
    }

    @discardableResult
    func resetSavedUserName(_ id: UUID) -> Bool {
        guard canEditSavedGroups else { groupErrorMessage = groupStorageNotice; return false }
        do { try groupRepository.resetUserName(id) } catch { reportGroupStorageError(error); return false }
        refreshGroupStorageStatus(); groupErrorMessage = nil
        return true
    }

    @discardableResult
    func renameGroupMember(_ memberID: String, in groupID: UUID, displayName: String) -> Bool {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard IntercomGroup.isValidName(name) else { groupErrorMessage = "Enter a valid display name."; return false }
        return setGroupMemberName(memberID, in: groupID, localName: name)
    }

    @discardableResult
    func resetGroupMemberName(_ memberID: String, in groupID: UUID) -> Bool {
        setGroupMemberName(memberID, in: groupID, localName: nil)
    }

    private func setGroupMemberName(_ memberID: String, in groupID: UUID, localName: String?) -> Bool {
        guard canEditSavedGroups else { groupErrorMessage = groupStorageNotice; return false }
        do { try groupRepository.setMemberName(memberID, in: groupID, localName: localName) } catch {
            reportGroupStorageError(error); return false
        }
        refreshGroupStorageStatus(); groupErrorMessage = nil
        return true
    }
}
