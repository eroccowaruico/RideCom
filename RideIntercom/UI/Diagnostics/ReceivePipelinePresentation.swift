import AudioCore
import AudioMixer
import RTC
import Codec
import VADGate
import SoundIsolation
import Foundation

/// Pure projection of one captured input; owns no live state.
struct ReceivePipelinePresentation {
    let input: DiagnosticsInput
    private let playoutObservations: [String: (state: PipelineStepState, elapsed: String?)]
    var receivePeerStates: [String: PipelineStepState] { playoutObservations.mapValues { $0.state } }

    var flowSteps: [PipelineStep] {
        [rtcReceiveStep, codecDecodeStep, peerBusStep, receiveMixStep, outputBusStep, outputEffectChainStep, outputStep]
    }

    init(input: DiagnosticsInput) {
        self.input = input
        var observations: [String: (state: PipelineStepState, elapsed: String?)] = [:]
        if input.isAudioReady {
            for route in input.audioMixerSnapshot.routes
                where route.destinationBusID == AppAudioReceiver.mixBusID {
                guard let peerID = AppAudioReceiver.peerID(fromBusID: route.sourceBusID) else { continue }
                let bus = input.mixerBusSnapshot(id: route.sourceBusID)
                let lastScheduledAt = bus?.sources.compactMap(\.lastScheduledAt).max()
                observations[peerID] = input.observation(lastScheduledAt)
            }
        }
        playoutObservations = observations
    }

    func peerPlayoutStep(for peerID: String) -> PipelineStep {
        receiveMixerStep(identity: ("peer-playout", "waveform"), title: "Playout",
            detail: playoutDetail(for: peerID), state: playoutObservations[peerID]?.state ?? .waiting,
            accessibilityIdentifier: "receive-peer-playout")
    }

    private func playoutDetail(for peerID: String) -> String {
        guard let observation = playoutObservations[peerID] else { return "Not measured" }
        let scheduled = observation.elapsed.map { "Last schedule · \($0)" }
        guard let bus = input.mixerBusSnapshot(id: AppAudioReceiver.peerBusID(for: peerID)),
              let source = bus.sources.first(where: { $0.bufferedDuration != nil }),
              let duration = source.bufferedDuration else { return scheduled ?? "Not measured" }
        let queued = String(format: "%.0f ms", duration * 1_000)
        let adjustments = source.playoutAdjustmentCount.map(String.init) ?? "Not measured"
        let summary = "\(queued) queued / Adjustments: \(adjustments) / Resets: \(source.playbackResetCount)"
        return "\(summary) / \(scheduled ?? "Last schedule: Not measured")"
    }

    func peerDecodeStep(for peerID: String) -> PipelineStep {
        decodeStep(input.receiveDecodeDiagnostics.peerCounts[peerID] ?? .init(), forPeer: true)
    }

    func peerRTCReceiveStep(for member: GroupMember, paths: String) -> PipelineStep {
        let control = "\(member.connectionState.rawValue) / \(member.authenticationState.rawValue) / \(paths)"
        let receipt = audioReceipt(input.rtcReceiptTimes.byPeer[member.id])
        let audio = input.isAudioReady ? receipt.detail : "Media Idle"
        return PipelineStep(
            id: "rtc-receive-peer", package: "RTC", title: "RTC RX", detail: "\(control) / \(audio)",
            icon: "dot.radiowaves.left.and.right", state: input.isAudioReady ? receipt.state : .idle,
            accessibilityIdentifier: "receive-peer-rtc-step"
        )
    }

    private func audioReceipt(_ timestamp: TimeInterval?, packetCount: String = "")
        -> (detail: String, state: PipelineStepState) {
        let observation = input.observation(timestamp)
        guard let elapsed = observation.elapsed else { return ("Audio RX not measured" + packetCount, .waiting) }
        let activity = observation.state == .passing ? "Audio received" : "Audio RX idle"
        return (activity + packetCount + " / Last receipt · \(elapsed)", observation.state)
    }

    private var receivePeerBusCount: Int { playoutObservations.count }
    private var mixState: PipelineStepState {
        playoutObservations.values.contains { $0.state == .passing } ? .passing : .waiting
    }

    private var outputBusDetail: String {
        let bus = input.mixerBusSnapshot(id: AppAudioReceiver.mixBusID)
        return bus.map { "\(receivePeerBusCount) in / \($0.effectCount) FX / OUT \(Int($0.volume * 100))%" }
            ?? "\(receivePeerBusCount) in / OUT \(Int(input.outputVolume * 100))%"
    }

    private func receiveMixerStep(identity: (id: String, icon: String), title: String,
                                  detail: @autoclosure () -> String, state: @autoclosure () -> PipelineStepState,
                                  accessibilityIdentifier: String, additionalDetail: String? = nil) -> PipelineStep {
        let summary = input.isAudioReady ? detail() : "Not available"
        return PipelineStep(
            id: identity.id, package: "AudioMixer", title: title,
            detail: additionalDetail.map { "\(summary) · \($0)" } ?? summary,
            icon: identity.icon, state: input.isAudioReady ? state() : .idle,
            accessibilityIdentifier: accessibilityIdentifier
        )
    }

    func peerIsolationEnabled(for peerID: String) -> Bool {
        input.isolationSettings.receivePeerEnabled[peerID] ?? IntercomViewModel.defaultReceiveSoundIsolationEnabled
    }

    func peerIsolationDetail(for peerID: String) -> String {
        pipelineIsolationDetail(
            isEnabled: peerIsolationEnabled(for: peerID),
            chain: playoutObservations[peerID] == nil ? nil : input.receivePeerEffectChainSnapshot(peerID: peerID))
    }

    struct PeerDetail {
        let status: RTCRuntimeStatus?
        let codec: CodecRuntimeReport?
        let vad: VADGateRuntimeSnapshot?
        let isolation: VoiceIsolationRuntimeSnapshot?
        let paths: String
        let effectStages: [EffectChainStage]
        let volume: Float
        let age: Int?
        let isStale: Bool
    }

    func peerDetail(for peerID: String) -> PeerDetail {
        let status = input.receivePeerRuntimeStatuses[peerID]
        let age = status.map { max(0, input.capturedAt - $0.generatedAt) }
        return PeerDetail(
            status: status,
            codec: status?.packageReports.first { $0.package == "Codec" }
                .flatMap { try? $0.decodeJSON(CodecRuntimeReport.self) },
            vad: status?.packageReports.first { $0.package == "VADGate" }
                .flatMap { try? $0.decodeJSON(VADGateRuntimeSnapshot.self) },
            isolation: status?.packageReports.first {
                $0.package == "SoundIsolation" && $0.kind == "transmitRuntimeSnapshot"
            }
                .flatMap { try? $0.decodeJSON(VoiceIsolationRuntimeSnapshot.self) },
            paths: peerPathDetail(for: peerID),
            effectStages: input.receivePeerEffectChainSnapshot(peerID: peerID).stages.map(EffectChainStage.init),
            volume: input.receivePeerVolumes[peerID] ?? IntercomViewModel.defaultRemoteOutputVolume,
            age: age.map(Int.init), isStale: (age ?? 0) > 15
        )
    }

    var rtcReceiveStep: PipelineStep {
        let value: (detail: String, state: PipelineStepState)
        if !input.isAudioReady {
            value = ("Media Idle", .idle)
        } else if input.selectedGroupConnectionState != .localConnected
                    && input.selectedGroupConnectionState != .internetConnected {
            value = ("Control Waiting", .waiting)
        } else {
            let received = input.receivedVoicePacketCount
            let dropped = input.droppedAudioPacketCount
            let peers = """
                \(input.routeLabel) / \(input.connectedPeerCount) connected / \
                \(input.authenticatedPeerCount) authenticated
                """
            let media = received > 0 || dropped > 0 ? " / Received packets \(received)" : ""
            let receipt = audioReceipt(input.rtcReceiptTimes.latest, packetCount: media)
            let failures = dropped > 0 ? " / Dropped packets \(dropped)" : ""
            value = ("\(peers) / \(receipt.detail)" + failures, receipt.state)
        }
        return PipelineStep(
            id: "rtc-receive", package: "RTC", title: "RTC RX", detail: value.detail,
            icon: "dot.radiowaves.left.and.right", state: value.state,
            accessibilityIdentifier: "receive-pipeline-rtc-step"
        )
    }

    var codecDecodeStep: PipelineStep {
        decodeStep(input.receiveDecodeCounts)
    }

    private func decodeStep(_ counts: ReceiveDecodeCounts, forPeer: Bool = false) -> PipelineStep {
        let hasPCM = input.isAudioReady && counts.pcmPackets > 0
        let value: (detail: String, state: PipelineStepState)
        if input.isAudioReady {
            let pcm = hasPCM || counts.failures > 0 ? "PCM \(counts.pcmPackets)" : "No PCM observed"
            let decoded = input.observation(counts.lastPCMAt)
            let lastPCM = counts.lastPCM.flatMap { pcm in
                decoded.elapsed.map { " / Last PCM · \(pcm.codec.diagnosticsLabel) · \($0)" }
            } ?? ""
            let failures = counts.failures > 0 ? " / Decode errors \(counts.failures)" : ""
            let failure = input.observation(counts.lastFailureAt)
            let lastError = failure.elapsed.map { " / Last error · \($0)" } ?? ""
            let blocked = decoded.state == .waiting && failure.state == .passing
            value = (pcm + lastPCM + failures + lastError, blocked ? .blocked : decoded.state)
        } else {
            value = ("Not available", .idle)
        }
        let detail = forPeer ? "\(value.detail) / packets/s: Not measured" : value.detail
        return PipelineStep(
            id: forPeer ? "peer-decode" : "codec-decode", package: "Codec", title: "Decode", detail: detail,
            icon: hasPCM ? "cpu.fill" : "cpu", state: value.state,
            accessibilityIdentifier: forPeer ? "receive-peer-decode" : "receive-pipeline-codec-step"
        )
    }

    var peerBusStep: PipelineStep {
        receiveMixerStep(identity: ("peer-bus", "person.2.wave.2"), title: "Peer Buses",
            detail: "\(receivePeerBusCount) peer buses", state: mixState,
            accessibilityIdentifier: "receive-pipeline-peer-bus-step")
    }

    var receiveMixStep: PipelineStep {
        let routeLabel = receivePeerBusCount == 1 ? "route" : "routes"
        return receiveMixerStep(identity: ("receive-mix", "arrow.triangle.merge"), title: "Mix Down",
            detail: "\(receivePeerBusCount) \(routeLabel) → \(AppAudioReceiver.mixBusID)", state: mixState,
            accessibilityIdentifier: "receive-pipeline-mix-step")
    }

    var outputBusStep: PipelineStep {
        receiveMixerStep(identity: ("master-bus", "waveform.path.ecg"), title: "RX Master",
            detail: outputBusDetail, state: mixState, accessibilityIdentifier: "receive-pipeline-master-bus-step",
            additionalDetail: pipelineIsolationDetail(isEnabled: input.isolationSettings.receiveMixEnabled,
                chain: input.isAudioReady ? input.receiveOutputEffectChainSnapshot : nil))
    }

    var outputEffectChainStep: PipelineStep {
        receiveMixerStep(identity: ("master-effects", "wand.and.sparkles"), title: "Master FX",
            detail: input.receiveOutputEffectChainSnapshot.summary,
            state: EffectChainStage.combinedState(of: outputEffectStages),
            accessibilityIdentifier: "receive-pipeline-master-effects-step")
    }

    private struct OutputDescription {
        let detail: String
        let icon: String
        let state: PipelineStepState
    }

    var outputStep: PipelineStep {
        let value: OutputDescription
        if input.isOutputMuted {
            value = OutputDescription(detail: "Muted", icon: "speaker.slash.fill", state: .muted)
        } else if input.outputVolume == 0 {
            value = OutputDescription(detail: "Volume 0%", icon: "speaker.slash.fill", state: .waiting)
        } else if !input.isAudioReady {
            value = OutputDescription(detail: "Not available", icon: "speaker", state: .idle)
        } else if input.usesNativeOutput {
            let lifetime = AppAudioPipeline.nativeOutputObservationLifetime
            let output = input.observation(input.lastNativeAudibleOutputAt, maximumAge: lifetime)
            let audible = output.elapsed.map { "Last audible PCM · \($0)" } ?? "No audible PCM observed"
            let rendered = input.observation(input.lastNativeRenderAt, maximumAge: lifetime)
            let render = rendered.elapsed.map { " / Last render · \($0)" } ?? ""
            value = OutputDescription(detail: audible + render, icon: "speaker.wave.2.fill", state: output.state)
        } else if let elapsed = input.observation(input.lastPlaybackScheduledAt).elapsed {
            value = OutputDescription(detail: "Playback scheduled · \(elapsed) / Render not measured",
                                      icon: "speaker.wave.2.fill", state: .waiting)
        } else {
            value = OutputDescription(detail: "No playback scheduled / Render not measured",
                                      icon: "speaker.wave.2.fill", state: .waiting)
        }
        return PipelineStep(
            id: "output", package: "SessionManager", title: "Output", detail: value.detail,
            icon: value.icon, state: value.state, accessibilityIdentifier: "receive-pipeline-output-step"
        )
    }

    var outputEffectStages: [EffectChainStage] {
        input.receiveOutputEffectChainSnapshot.stages.map(EffectChainStage.init(snapshot:))
    }

    /// The master effects split by the bus that runs them, so each sits in that bus's frame.
    var mixBusEffectStages: [EffectChainStage] { effectStages(ofBus: AppAudioReceiver.mixBusID) }
    var outputBusEffectStages: [EffectChainStage] { effectStages(ofBus: AppAudioReceiver.outputBusID) }

    private func effectStages(ofBus id: String) -> [EffectChainStage] {
        AudioEffectChainSnapshot(id: id, effects: input.mixerBusSnapshot(id: id)?.effectChain ?? [])
            .stages.map(EffectChainStage.init(snapshot:))
    }

    var receiveOutputMix: ReceiveOutputMixSnapshot {
        ReceiveOutputMixSnapshot(
            sourceBusCount: receivePeerBusCount,
            receivedFrameCount: input.receivedVoicePacketCount,
            outputLevel: input.diagnosticsOutputLevel,
            outputPeakLevel: input.diagnosticsOutputPeakLevel,
            outputVolume: input.outputVolume,
            effectSummary: input.receiveOutputEffectChainSnapshot.compactSummary,
            isMuted: input.isOutputMuted,
            state: outputBusStep.state
        )
    }
}

extension ReceivePipelinePresentation {
    func peerBusStep(for peerID: String, detail: PeerDetail) -> PipelineStep {
        let effects = input.mixerBusSnapshot(id: AppAudioReceiver.peerBusID(for: peerID)).map { _ in
            detail.effectStages.isEmpty ? "No effects" : "\(detail.effectStages.count) FX"
        } ?? "FX not measured"
        let state = playoutObservations[peerID]?.state ?? (input.isAudioReady ? .waiting : .idle)
        return PipelineStep(
            id: "peer-bus", package: "AudioMixer", title: "Peer Bus",
            detail: "Volume \(Int(detail.volume * 100))% / \(effects)",
            icon: "slider.horizontal.3", state: state, accessibilityIdentifier: "receive-peer-bus-step"
        )
    }

    var receiveParticipants: [GroupMember] {
        var members = Array(input.selectedGroup?.members.dropFirst() ?? [])
        guard let connectedIDs = input.connectedPeerIDs else { return members }
        let authenticated = Set(input.authenticatedPeerIDs)
        let connected = Set(connectedIDs).union(authenticated)
        for index in members.indices {
            let id = members[index].id
            if connected.contains(id) {
                members[index].connectionState = .connected
                members[index].authenticationState = authenticated.contains(id) ? .authenticated : .pending
            } else if members[index].connectionState == .connected {
                members[index].leaveCall()
            }
        }
        let knownIDs = Set(members.map(\.id))
        let extraIDs = authenticated.union(playoutObservations.keys).subtracting(knownIDs).sorted()
        return members + extraIDs.map { id in
            GroupMember(id: id, displayName: id,
                authenticationState: authenticated.contains(id) ? .authenticated : .open,
                connectionState: authenticated.contains(id) ? .connected : .offline)
        }
    }

    func peerPathDetail(for peerID: String) -> String {
        guard let path = input.networkDiagnostics?.peers.first(where: { $0.peerID.rawValue == peerID }) else {
            return "Path not measured"
        }
        let route = path.route == .webRTC ? "Internet" : (path.path.count > 2 ? "Local relayed" : "Local direct")
        let age = max(0, input.capturedAt - path.observedAt)
        return "Last path: \(route) · \(Int(age))s ago\(age > 15 ? " · Stale" : "")"
    }
}
