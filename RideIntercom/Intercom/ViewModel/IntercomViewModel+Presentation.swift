import Foundation
import RTC

extension IntercomViewModel {
    var standardCallStatus: StandardCallStatus { callStatus(for: selectedGroup?.id) }

    /// A fixed diagnostic for an already-authorized trial caller. Media startup is not playback.
    var trialCallProgress: String {
        let route: String
        switch (availableCallRoutes.contains(.multipeer), availableCallRoutes.contains(.webRTC)) {
        case (false, false): route = "none"
        case (true, false): route = "nearby"
        case (false, true): route = "internet"
        case (true, true): route = "both"
        }
        let group = authenticatedPeerIDs.isEmpty ? "waiting" : "authenticated"
        let identity = hasVerifiedParticipant ? "verified" : "waiting"
        let access = callAccessState.isEstablished ? "established" : (canPrepareCallMedia ? "allowed" : "waiting")
        let audio = isAudioReady ? "ready" : "waiting"
        let media = isCallMediaStarted ? "started" : "waiting"
        return "route=\(route) group=\(group) identity=\(identity) access=\(access) audio=\(audio) media=\(media)"
    }

    private var hasVerifiedParticipant: Bool {
        currentRepresentativeProfiles.values.contains { $0.verified != nil && $0.membershipID != nil }
    }

    func callStatus(for groupID: UUID?) -> StandardCallStatus {
        guard let groupID else { return .chooseDestination }
        guard groupID == activeGroupID, hasAnyActiveGroupConnection else { return .ready }
        if isAudioPausedForDeviceChange { return .audioPaused }
        if !isAudioReady, audioErrorMessage != nil { return .audioUnavailable }
        return isAudioReady && hasVerifiedParticipant
            && (!enforceCallAccess || callAccessState.isEstablished) ? .inCall : .connecting
    }

    func setInterfaceMode(_ mode: InterfaceMode) {
        guard canStartCalls, interfaceMode != mode else { return }
        interfaceMode = mode
        saveAppSettings()
    }

    /// Advanced always shows Groups; Standard only when the person has turned the tab on.
    var isGroupsTabVisible: Bool { interfaceMode == .advanced || showsGroupsTab }

    func setShowsGroupsTab(_ shows: Bool) {
        guard canStartCalls, showsGroupsTab != shows else { return }
        if !shows { acknowledgeVisibleGroupTabInvitations() }
        showsGroupsTab = shows
        saveAppSettings()
    }
}
