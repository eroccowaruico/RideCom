import CallControl
import Foundation
import Logging

struct AccountInvitationAwaitingEnrollment {
    let url: URL
    let call: CallReference
    let expiresAt: TimeInterval?

    static let notice = "Preparing Internet calling to open this invitation."
}

extension IntercomViewModel {
    func acceptInviteURL(
        _ url: URL, now: TimeInterval = Date().timeIntervalSince1970, connectIfIdle: Bool = true
    ) throws {
        discardWaitingAccountInvitation()
        groupErrorMessage = nil
        inviteStatusMessage = nil
        let accepted: IntercomGroup?
        do {
            guard canStartCalls else {
                groupErrorMessage = groupStorageNotice
                throw IntercomGroupError.storageUnavailable
            }
            let token = try decodeInviteURL(url, now: now)
            if let recipient = token.recipientAccount, localAccountPrincipal == nil {
                if waitForAccountInvitation(url, recipient: recipient, expiresAt: token.expiresAt) { return }
                throw GroupInviteTokenError.accountVerificationRequired
            }
            accepted = try applyInvite(token, now: now, connectIfIdle: connectIfIdle)
        } catch {
            let rejection = InviteRejection(error)
            AppLoggers.app.warning("app.deeplink.invite.rejected", metadata: InviteDeepLinkLog.rejected(rejection))
            // Storage and account failures already carry their own recovery action.
            if groupErrorMessage == nil { groupErrorMessage = rejection.notice }
            throw error
        }
        if let accepted {
            if accepted.kind == .group {
                resumeOrdinaryGroupReply(for: accepted)
                requestInvitationInternetReply(restart: true)
            }
            AppLoggers.app.info(
                "app.deeplink.invite.accepted",
                metadata: InviteDeepLinkLog.accepted(groupID: accepted.id, kind: accepted.kind))
        } else {
            AppLoggers.app.warning(
                "app.deeplink.invite.rejected",
                metadata: InviteDeepLinkLog.rejected(.conflictingDirectInvitation))
        }
    }

    private func waitForAccountInvitation(
        _ url: URL, recipient: AccountPrincipal, expiresAt: TimeInterval?
    ) -> Bool {
        guard hasAutomaticInternetEnrollmentProof, !hasAnyActiveGroupConnection,
              automaticInternetEnrollment.waitingCall == nil, callMicrophonePermissionRequest == nil,
              contactInvitationSession == nil, let origin = internetSettingsStore.fixedWorkerOrigin,
              recipient.issuer == IdentityEncoding.origin(origin) else { return false }
        automaticInternetEnrollment.waitingInvitation = .init(
            url: url, call: currentCallReference, expiresAt: expiresAt)
        groupErrorMessage = AccountInvitationAwaitingEnrollment.notice
        reconcileAutomaticInternetEnrollment()
        return true
    }

    func discardWaitingAccountInvitation(reason: InviteRejection? = nil) {
        guard automaticInternetEnrollment.waitingInvitation != nil else { return }
        automaticInternetEnrollment.waitingInvitation = nil
        if groupErrorMessage == AccountInvitationAwaitingEnrollment.notice { groupErrorMessage = reason?.notice }
    }

    func reconcileWaitingAccountInvitation(needsAppleConfirmation: Bool) {
        guard let waiting = automaticInternetEnrollment.waitingInvitation else { return }
        if !canPrepareInternetCredential || !canStartCalls || !matchesCurrentCall(waiting.call) {
            discardWaitingAccountInvitation()
        } else if let deadline = waiting.expiresAt, deadline <= Date().timeIntervalSince1970 {
            discardWaitingAccountInvitation(reason: .expired)
        } else if needsAppleConfirmation {
            discardWaitingAccountInvitation(reason: .accountVerificationRequired)
        }
    }

    func takeWaitingAccountInvitation() -> URL? {
        guard let waiting = automaticInternetEnrollment.waitingInvitation else { return nil }
        discardWaitingAccountInvitation(reason: localAccountPrincipal == nil ? .accountVerificationRequired : nil)
        guard canStartCalls, canPrepareInternetCredential, matchesCurrentCall(waiting.call),
              !hasAnyActiveGroupConnection, automaticInternetEnrollment.waitingCall == nil,
              callMicrophonePermissionRequest == nil, contactInvitationSession == nil,
              localAccountPrincipal != nil else { return nil }
        return waiting.url
    }

    /// Returns the joined group, or nil when a crossed direct invitation keeps the existing call.
    private struct InvitationAcceptance {
        let invitation: AcceptedDirectInvitation
        let inviterName: String
        let now: TimeInterval
        let connectIfIdle: Bool
    }

    private func applyInvite(
        _ token: GroupInviteToken, now: TimeInterval, connectIfIdle: Bool
    ) throws -> IntercomGroup? {
        guard token.isAddressed(to: localMemberIdentity.memberID, principal: localAccountPrincipal) else {
            throw GroupInviteTokenError.wrongRecipient
        }
        let kind: IntercomGroup.Kind = token.recipientMemberID == nil && token.accountPair == nil ? .group : .direct
        let existing = groups.first { $0.id == token.groupID }
        if let existing, existing.kind != kind || existing.accountPair != token.accountPair {
            throw GroupInviteTokenError.incompatibleCall
        }

        let accepted = try token.accept(
            signer: internetSettingsStore.invitationSigner(memberID: localMemberIdentity.memberID),
            displayName: localMemberIdentity.displayName, trust: try internetSettingsStore.identityTrust(),
            now: now)
        guard kind != .group || !groupRepository.hasRetiredGroupLink(accepted) else {
            throw GroupInviteTokenError.retiredGroupLink
        }
        let previous: GroupAccessCredential?
        do { previous = try groupRepository.credential(for: token.groupID) } catch {
            reportGroupStorageError(error); throw error
        }
        // Account calls converge by principal, independently of which device invited.
        // Do not replace a call that has already connected; reconnect explicitly.
        let keepsLocalKey = token.accountPair.map { $0.first == localAccountPrincipal }
            ?? (localMemberIdentity.memberID < token.inviterMemberID)
        let changesKey = previous?.secret != token.groupSecret
        if kind == .direct, previous != nil, changesKey, let existing, keepsLocalKey {
            selectGroup(existing, connectIfIdle: connectIfIdle)
            groupCallIssue = .crossedDirectInvitation(groupID: existing.id)
            return nil
        }
        guard !changesKey || activeGroupID != token.groupID else {
            throw GroupInviteTokenError.activeGroupKeyChanged
        }
        let acceptance = InvitationAcceptance(
            invitation: accepted, inviterName: groupRepository.inviterName(for: token),
            now: now, connectIfIdle: connectIfIdle)
        if let existing, !changesKey || token.accountPair != nil {
            return try updateGroupFromInvite(
                existing, acceptance: acceptance, replacementKey: changesKey ? token.groupSecret : nil)
        }
        return try saveGroupFromInvite(token, kind: kind, acceptance: acceptance)
    }

    private func decodeInviteURL(_ url: URL, now: TimeInterval) throws -> GroupInviteToken {
        let token: GroupInviteToken
        do { token = try GroupInviteTokenCodec.decodeJoinURL(url) } catch let error as GroupInviteTokenError {
            throw error
        } catch { throw GroupInviteTokenError.invalidTokenEncoding }
        guard !token.isExpired(now: now) else {
            throw GroupInviteTokenError.expired
        }
        return token
    }

    private func updateGroupFromInvite(
        _ existing: IntercomGroup, acceptance: InvitationAcceptance, replacementKey: String?
    ) throws -> IntercomGroup {
        do {
            try groupRepository.acceptInvitation(
                acceptance.invitation, inviterName: acceptance.inviterName,
                retainingMemberIDs: Set(currentRepresentativeProfiles.keys),
                replacementAccountCallKey: replacementKey, now: acceptance.now)
            refreshStoredAccountCall(existing.id)
            refreshGroupStorageStatus()
        } catch { reportGroupStorageError(error); throw error }
        let joined = groups.first { $0.id == existing.id } ?? existing
        if replacementKey != nil, selectedGroup?.id == joined.id { selectedGroup = nil }
        selectGroup(joined, connectIfIdle: acceptance.connectIfIdle)
        inviteStatusMessage = "JOINED \(existing.name)"
        return joined
    }

    private func saveGroupFromInvite(
        _ token: GroupInviteToken, kind: IntercomGroup.Kind, acceptance: InvitationAcceptance
    ) throws -> IntercomGroup {
        let accepted = acceptance.invitation
        let inviterName = acceptance.inviterName
        var members = [GroupMember(id: localMemberIdentity.memberID, displayName: localMemberIdentity.displayName)]
        let ownOtherDevice = accepted.inviter.principal != nil && accepted.inviter.principal == localAccountPrincipal
        if token.inviterMemberID != localMemberIdentity.memberID && !ownOtherDevice {
            members.append(GroupMember(id: token.inviterMemberID, displayName: inviterName))
        }
        var devices: [String: AccountDeviceBinding] = [:]
        if token.accountPair != nil || kind == .group {
            if let local = localAccountPrincipal {
                let signer = try internetSettingsStore.invitationSigner(memberID: localMemberIdentity.memberID)
                devices[signer.memberID] = .init(principal: local, publicKey: signer.publicKey)
            }
            if let remote = accepted.inviter.principal, !ownOtherDevice {
                devices[token.inviterMemberID] = .init(principal: remote, publicKey: accepted.inviter.publicKey)
            }
        }
        let group = try IntercomGroup(
            id: token.groupID,
            name: token.groupName,
            members: members,
            kind: kind, accountPair: token.accountPair, accountDevices: devices
        )
        var updated = groups
        if let existingIndex = updated.firstIndex(where: { $0.id == group.id }) {
            updated[existingIndex] = group
        } else {
            updated.insert(group, at: 0)
        }
        do {
            try groupRepository.save(updated, credential: .init(groupID: token.groupID, secret: token.groupSecret),
                                     acceptedInvitation: accepted, inviterName: inviterName, now: acceptance.now)
            refreshGroupStorageStatus()
        } catch {
            reportGroupStorageError(error)
            throw error
        }
        groups = updated
        if selectedGroup?.id == group.id { selectedGroup = nil }
        selectGroup(group, connectIfIdle: acceptance.connectIfIdle)
        inviteStatusMessage = "JOINED \(token.groupName)"
        return group
    }
}
