import Foundation
import RTC

enum CallNotificationConnectionIssue {
    case internetDisabled
    case networkUnavailable

    var message: LocalizedStringResource {
        switch self {
        case .internetDisabled:
            "Turn on Internet in RideCom settings to join from this notification."
        case .networkUnavailable:
            "Connect to the Internet to join from this notification."
        }
    }
}

extension IntercomViewModel {
    func makeCallNotifications() -> CallNotifications {
        #if DEBUG && RIDEINTERCOM_VALIDATION && targetEnvironment(simulator)
        if NotificationResponseFixture.usesLoopbackWorker {
            return makeCallNotifications(client: NotificationResponseFixture.client())
        }
        #endif
        return makeCallNotifications(client: InternetAccountClient())
    }

    private func makeCallNotifications(client: InternetAccountClient) -> CallNotifications {
        CallNotifications(
            store: internetSettingsStore, memberID: localMemberIdentity.memberID, client: client,
            isCurrentUser: { [weak self] in self?.canStartCalls == true },
            contacts: { [weak self] in self?.savedRemoteUsers ?? [] },
            permitsNotificationInternet: { [weak self] in self?.permitsNotificationInternet == true },
            hasNotificationNetworkPath: { [weak self] in self?.networkPathIsAvailable == true })
    }

    var permitsNotificationInternet: Bool {
        !usesPreviewTrial && callNotificationConnectionIssue == nil
    }

    var callNotificationConnectionIssue: CallNotificationConnectionIssue? {
        if !enabledRTCTransportRoutes.contains(.webRTC) { return .internetDisabled }
        return networkPathIsAvailable == false ? .networkUnavailable : nil
    }

    func clearObsoleteCallNotificationConnectionNotice() {
        if let notice = callNotificationConnectionNotice, notice != callNotificationConnectionIssue {
            callNotificationConnectionNotice = nil
        }
    }

    func resumeNotificationInternetWork() {
        guard notifications.canAttemptNotificationCleanup else { return }
        let allowRegistration = permitsNotificationInternet
        Task { [weak self] in
            guard let self else { return }
            async let revocations: Void = notifications.retryRevocations()
            await notifications.retryDeviceRegistration(allowRegistration: allowRegistration)
            await revocations
        }
    }

    func suspendNotificationInternetWork(keepingCleanup: Bool = false) {
        notifications.cancelTapLookups()
        notifications.cancelDeviceOperations(keepingRemovals: keepingCleanup)
        notifications.cancelSavedGrantRevocations(keepingCleanup: keepingCleanup)
    }

    /// Registers for notifications by itself when the OS allows them and lets every saved person notify you.
    func startNotifications() async {
        requestInvitationInternetReply()
        if !usesPreviewTrial {
            await notifications.start()
            sendNotificationPermissions()
        }
        await synchronizeGroupDeliveries()
    }
    /// Application data is a broadcast API. Personal grants therefore use only
    /// an account-bound direct call with exactly its intended peer connected.
    private func notificationExchangeContext() -> (peerID: String, group: IntercomGroup)? {
        guard canStartCalls, let local = localAccountPrincipal, let activeGroupID,
              let group = groups.first(where: { $0.id == activeGroupID }), group.kind == .direct,
              group.accountDevices[localMemberIdentity.memberID]?.principal == local,
              authenticatedPeerIDs.count == 1, connectedPeerIDs.count == 1,
              let peerID = authenticatedPeerIDs.first, connectedPeerIDs.first == peerID,
              let profile = peerProfiles[peerID]?.verified, profile.identity.memberID == peerID,
              let user = savedRemoteUsers.first(where: { $0.memberIDs.contains(peerID) }), let peer = user.principal,
              peer != local, peer.issuer == local.issuer, group.accountPair?.other(than: local) == peer,
              group.accountDevices[peerID]?.principal == peer,
              group.accountDevices[peerID]?.publicKey == profile.identity.publicKey,
              user.deviceKeys?[peerID] == profile.identity.publicKey,
              profile.identity.principal == nil || profile.identity.principal == peer else { return nil }
        return (peerID, group)
    }
    func sendNotificationPermissions() {
        guard notifications.hasPermissionsToShare, let context = notificationExchangeContext(),
              let signer = try? internetSettingsStore.invitationSigner(memberID: localMemberIdentity.memberID),
              context.group.accountDevices[localMemberIdentity.memberID]?.publicKey == signer.publicKey,
              let value = try? notifications.permissionMessage(for: context.peerID, signer: signer),
              let payload = try? JSONEncoder().encode(value), payload.count <= 8192 else { return }
        if let groupValue = try? notifications.groupPermissionMessage(for: context.peerID, signer: signer),
           let groupPayload = try? JSONEncoder().encode(groupValue), groupPayload.count <= 8192 {
            callSession.sendApplicationData(
                .init(namespace: CallNotificationPermissionMessage.groupNamespace, payload: groupPayload))
        }
        callSession.sendApplicationData(.init(namespace: CallNotificationPermissionMessage.namespace, payload: payload))
    }
    func receiveNotificationPermission(peerID: String, message: ApplicationDataMessage) {
        guard
            [CallNotificationPermissionMessage.namespace, CallNotificationPermissionMessage.groupNamespace]
                .contains(message.namespace), message.payload.count <= 8192,
              notificationExchangeContext()?.peerID == peerID,
              let value = message.decodedPayload(CallNotificationPermissionMessage.self, from: peerID) else { return }
        do {
            try notifications.receivePermission(value, peerID: peerID)
            requestGroupDeliverySync(
                message.namespace == CallNotificationPermissionMessage.groupNamespace ? .localChange : .refresh)
        } catch { /* Untrusted or unrelated capabilities cannot authorize a call. */  }
    }
}
