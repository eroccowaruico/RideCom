import AVFoundation
import Codec
import CryptoKit
import Foundation
import OSLog
import RTC
import SessionManager
import VADGate

extension IntercomViewModel {
    /// The local rider is the first member of every group.
    func withLocalMember(_ update: (inout GroupMember) -> Void) {
        withActiveGroup { group in
            guard !group.members.isEmpty else { return }
            update(&group.members[0])
        }
    }

    func withMember(_ peerID: String, _ update: (inout GroupMember) -> Void) {
        withActiveGroup { group in
            guard let index = group.members.firstIndex(where: { $0.id == peerID }) else { return }
            update(&group.members[index])
        }
    }

    func setVoiceActive(_ isActive: Bool) {
        isVoiceActive = isActive
        withLocalMember { $0.isTalking = isActive }
    }

    func resetVoiceLevelWindows() {
        localVoicePeakWindow = VoicePeakWindow()
        remoteVoicePeakWindows.removeAll()
    }

    func setLocalVoiceLevel(_ level: Float) {
        let clampedLevel = min(1, max(0, level))
        let peakLevel = localVoicePeakWindow.record(clampedLevel)
        withLocalMember { member in
            member.voiceLevel = clampedLevel
            member.voicePeakLevel = peakLevel
        }
    }

    func isRemoteMemberTalking(_ memberID: String, excluding peerID: String? = nil) -> Bool {
        remoteVoiceReceivedAt.keys.contains { $0 != peerID && mediaRepresentativeID(for: $0) == memberID }
    }

    func silenceRemotePeer(_ peerID: String, representedBy previousRepresentativeID: String? = nil) {
        remoteVoiceReceivedAt.removeValue(forKey: peerID)
        remoteVoicePeakWindows.removeValue(forKey: peerID)
        let memberID = previousRepresentativeID ?? mediaRepresentativeID(for: peerID)
        guard !isRemoteMemberTalking(memberID) else { return }
        withMember(memberID) { $0.silence() }
    }

    func isRemoteVoiceMeterSilenced(for member: GroupMember) -> Bool {
        member.isMuted && !isRemoteMemberTalking(member.id, excluding: member.id)
    }

    func setRemotePeerMuteState(peerID: String, isMuted: Bool) {
        let anotherDeviceIsTalking = isRemoteMemberTalking(peerID, excluding: peerID)
        withMember(peerID) { member in
            member.isMuted = isMuted
            if isMuted && !anotherDeviceIsTalking { member.silence() }
        }
    }

    func setLocalActiveCodec(_ codec: AudioCodecIdentifier) {
        withLocalMember { $0.activeCodec = codec }
    }

    func setRemotePeerCodec(_ peerID: String, codec: AudioCodecIdentifier) {
        withMember(peerID) { $0.activeCodec = codec }
    }

    func markPlayedAudioFrame(peerID: String) {
        withMember(mediaRepresentativeID(for: peerID)) { member in
            member.playedAudioFrameCount += 1
            member.queuedAudioFrameCount = max(0, member.queuedAudioFrameCount - 1)
        }
    }

    func markConnectedMembers(peerIDs: [String]) {
        let connectedPeerIDSet = Set(peerIDs)
        let authenticatedPeerIDSet = Set(authenticatedPeerIDs)
        withActiveGroup { group in
            for index in group.members.indices {
                let id = group.members[index].id
                if id == localMemberIdentity.memberID {
                    group.members[index].connectionState = isAudioReady ? .connected : .offline
                    group.members[index].authenticationState = .open
                } else if connectedPeerIDSet.contains(id) {
                    group.members[index].connectionState = .connected
                    group.members[index].authenticationState =
                        authenticatedPeerIDSet.contains(id) ? .authenticated : .pending
                } else {
                    group.members[index].leaveCall()
                }
            }
        }
    }

    func markMembers(_ state: PeerConnectionState) {
        withActiveGroup { group in
            for index in group.members.indices {
                let id = group.members[index].id
                if state == .offline { group.members[index].leaveCall() }
                group.members[index].connectionState = state
                if id == localMemberIdentity.memberID {
                    group.members[index].authenticationState = .open
                } else if state == .connected {
                    group.members[index].authenticationState =
                        authenticatedPeerIDs.contains(id) ? .authenticated : .pending
                } else if state == .connecting {
                    group.members[index].authenticationState = .pending
                }
            }
        }
    }

    @discardableResult
    func commitGroups(_ updated: [IntercomGroup], deliveries: [GroupDeliveryRecord] = []) -> Bool {
        guard canStartCalls else { groupErrorMessage = groupStorageNotice; return false }
        do {
            try groupRepository.save(updated, deliveries: deliveries)
            groups = updated
            refreshGroupStorageStatus()
            return true
        } catch {
            reportGroupStorageError(error)
            return false
        }
    }

    func credential(for group: IntercomGroup) throws -> GroupAccessCredential? {
        guard canStartCalls else { throw IntercomGroupError.storageUnavailable }
        let secret = try groupRepository.credential(for: group.id)?.secret ?? group.accessSecret
        guard let secret, !secret.isEmpty else { return nil }
        return GroupAccessCredential(groupID: group.id, secret: secret)
    }
}
