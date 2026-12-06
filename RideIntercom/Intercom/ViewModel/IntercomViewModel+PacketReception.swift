import AudioCore
import Foundation
import Logging
import RTC

struct AudioRouteChange: Equatable {
    let previousRoute: RouteKind
    let currentRoute: RouteKind
    let observedAt: TimeInterval
}

struct AudioReceiptObservation {
    var receivedAt: TimeInterval
    var route: RouteKind?
    var routeChange: AudioRouteChange?
}

extension IntercomViewModel {
    func handleReceivedAudioPacket(_ received: RTC.ReceivedAudioPacket, reception: AudioPacketReception) {
        let peerID = received.peerID.rawValue
        guard isAudioReady, authenticatedPeerIDs.contains(peerID) else {
            return
        }

        // Local delivery is observable even when the decoder rejects the packet.
        let receivedAt = Date().timeIntervalSince1970
        lastReceivedAudioAt = receivedAt
        var receipt = peerAudioReceipts[peerID] ?? .init(receivedAt: receivedAt)
        receipt.receivedAt = receivedAt
        if let route = received.receivedOn, route != receipt.route {
            if let previous = receipt.route {
                receipt.routeChange = .init(previousRoute: previous, currentRoute: route, observedAt: receivedAt)
            }
            receipt.route = route
        }
        peerAudioReceipts[peerID] = receipt
        let level: Float
        switch reception {
        case .processed(let measured): level = measured
        case .unavailable: return
        case .decodeFailed(let errorType):
            AppLoggers.audio.warning(
                "audio.codec.decode_failed",
                metadata: .event("audio.codec.decode_failed", [
                    "codec": "\(received.packet.codec.rawValue)",
                    "errorType": "\(errorType)",
                    "isRecoverable": "true"
                ])
            )
            return
        case .failed(let errorType):
            AppLoggers.audio.warning(
                "audio.pipeline.receive_failed",
                metadata: .event("audio.pipeline.receive_failed", [
                    "errorType": "\(errorType)",
                    "isRecoverable": "true"
                ])
            )
            return
        }
        // A remote clock is untrusted and is not comparable with this device's
        // local activity/ducking timers. Arrival time owns local UI activity.
        receivedVoicePacketCount += 1
        if level >= 0.0001 { remoteVoiceReceivedAt[peerID] = receivedAt }
        applyReceivedVoiceMemberState(peerID: peerID, voiceLevel: level)
        if !isOutputMuted, overallOutputVolume > 0, remoteOutputVolume(for: peerID) > 0 {
            markPlayedAudioFrame(peerID: peerID)
        }
        setRemotePeerCodec(peerID, codec: received.packet.codec)
        refreshOtherAudioDuckingState(now: receivedAt)
    }

    func handleRouteMetrics(_ metrics: RTC.RouteMetrics) {
        lastRouteMetrics = metrics
        droppedAudioPacketCount = metrics.droppedAudioFrameCount
        jitterQueuedFrameCount = metrics.queuedAudioFrameCount
        receivedVoicePacketCount = max(receivedVoicePacketCount, metrics.receivedAudioFrameCount)
        if metrics.droppedAudioFrameCount > 0 || (metrics.packetLoss ?? 0) > 0.05 {
            AppLoggers.rtc.warning(
                "rtc.route.degraded",
                metadata: .event("rtc.route.degraded", [
                    "route": "\(metrics.route.rawValue)",
                    "packetLoss": "\(metrics.packetLoss ?? 0)",
                    "drop": "\(metrics.droppedAudioFrameCount)"
                ])
            )
        }
    }

    func discardUnauthenticatedAudioReceipts() {
        guard !peerAudioReceipts.isEmpty else { return }
        peerAudioReceipts = peerAudioReceipts.filter { authenticatedPeerIDs.contains($0.key) }
    }

    func resetAudioReceiptObservations() {
        lastReceivedAudioAt = nil
        peerAudioReceipts.removeAll()
    }

    func applyReceivedVoiceMemberState(peerID: String, voiceLevel: Float) {
        let clampedLevel = min(1, max(0, voiceLevel))
        let peakLevel = remoteVoicePeakWindows[peerID, default: VoicePeakWindow()].record(clampedLevel)
        let memberID = mediaRepresentativeID(for: peerID)
        let anotherDeviceIsTalking = isRemoteMemberTalking(memberID, excluding: peerID)
        withMember(memberID) { member in
            member.isTalking = remoteVoiceReceivedAt[peerID] != nil || anotherDeviceIsTalking
            if clampedLevel > 0 || !anotherDeviceIsTalking {
                member.voiceLevel = clampedLevel
                member.voicePeakLevel = peakLevel
            }
            member.receivedAudioPacketCount += 1
            member.queuedAudioFrameCount += 1
        }
    }

    func removeDisconnectedAuthenticatedPeers(connectedPeerIDs: [String]) {
        let connectedPeerIDSet = Set(connectedPeerIDs)
        let disconnectedPeerIDs = authenticatedPeerIDs.filter { !connectedPeerIDSet.contains($0) }
        authenticatedPeerIDs.removeAll { !connectedPeerIDSet.contains($0) }
        updatePeerProfilesAfterDeparture(peerProfiles.filter { connectedPeerIDSet.contains($0.key) })

        for peerID in disconnectedPeerIDs {
            do { try audioPipeline.stopReceivePeer(peerID) } catch {
                audioErrorMessage = "Could not release the rider's audio. Reconnect to reset audio."
            }
            silenceRemotePeer(peerID)
            remoteRuntimeStatuses.removeValue(forKey: peerID)
        }
    }
}
