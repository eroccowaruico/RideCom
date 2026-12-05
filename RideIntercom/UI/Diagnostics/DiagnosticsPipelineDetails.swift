import SwiftUI
import AudioCore
import RTC
import Codec
import VADGate
import SoundIsolation

/// Inside the RTC frame: the last dispatch, then Local and Internet branching off the line.
struct DiagnosticsTransmitRoutes: View {
    let presentation: TransmitPipelinePresentation

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let dispatch = presentation.outboundRoutes(now: context.date.timeIntervalSince1970)
            VStack(alignment: .leading, spacing: AppSpacing.extraSmall) {
                PipelineFrameValue(dispatch.summary)
                PipelineBranches(merges: false) {
                    ForEach(dispatch.branches) { branch in
                        PipelineStepFrame(branch)
                    }
                }
                PipelineFrameValue("Peer receipt: Not measured")
            }
        }
    }
}

/// The Participants frame: the totals, then one frame per participant. Those with a route to the mix
/// branch off the line, which runs on into Mix Down; those without sit above it, unconnected.
struct DiagnosticsReceiveDetails: View {
    let presentation: ReceivePipelinePresentation
    @Binding var expandedStage: String?

    var body: some View {
        let members = presentation.receiveParticipants
        let count = String(members.count)
        let states = presentation.receivePeerStates
        let routed = members.filter { states[$0.id] != nil }
        PipelineFrame(state: nil) {
            PipelineFrameHeader(title: "Participants", code: "receive-mix-topology", stateText: count)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "Participants"))
                .accessibilityValue(Text(verbatim: count))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("receive-mix-topology")
            PipelineStepSummary(step: presentation.codecDecodeStep)
            PipelineStepSummary(step: presentation.peerBusStep)
            if members.isEmpty { PipelineFrameValue("No participants") }
            ForEach(members.filter { states[$0.id] == nil }) { member in
                participant(member, state: nil)
                    .padding(.leading, PipelineFrameLayout.branchIndent)
            }
            if !routed.isEmpty {
                PipelineBranches(merges: true) {
                    ForEach(routed) { member in
                        participant(member, state: states[member.id])
                    }
                }
            }
        }
        .accessibilityIdentifier("diagnosticsReceiveDetails")
    }

    private func participant(_ member: GroupMember, state: PipelineStepState?) -> some View {
        let isOpen = expandedStage == member.id
        let isOffline = member.connectionState == .offline
        let connection = member.connectionState.rawValue
        let path = presentation.peerPathDetail(for: member.id)
        return PipelineFrame(state: state ?? .idle) {
            DisclosureGroup(isExpanded: Binding(
                get: { expandedStage == member.id },
                set: { expandedStage = $0 ? member.id : nil }
            )) {
                PipelineFrameDetails { sender(member) }
            } label: {
                VStack(alignment: .leading, spacing: AppSpacing.extraExtraSmall) {
                    PipelineFrameHeader(title: member.resolvedDisplayName, state: state ?? .idle,
                                        stateText: state?.statusText ?? connection)
                    if state != nil {
                        PipelineFrameValue("\(connection) / \(path)")
                    } else {
                        PipelineFrameValue(isOffline ? path : "\(path) / No mixer route")
                    }
                    PipelineFrameValue(presentation.peerIsolationDetail(for: member.id))
                }
                .opacity(state == nil ? PipelineFrameLayout.idleOpacity : 1)
            }
            if !isOffline { stages(member, isOpen: isOpen) }
        }
        .id(member.id)
    }

    @ViewBuilder private func sender(_ member: GroupMember) -> some View {
        let detail = presentation.peerDetail(for: member.id)
        let status = detail.status
        if member.connectionState == .offline {
            Text("Offline")
        } else {
            if status?.localMute == true {
                Label {
                    Text("Muted")
                } icon: {
                    Image(systemName: "mic.slash.fill").foregroundStyle(AppColorPalette.danger)
                }
            }
            Text(
                """
                Sender: \(status.map { $0.localMute ? "Muted" : "Unmuted" } ?? "Not measured") / codec \
                \(detail.codec.map { $0.activeConfiguration.codec.rawValue } ?? "Not measured") / bitrate \
                \(detail.codec?.activeConfiguration.activeBitRate.map { "\($0) bps" } ?? "Not measured") / \
                VAD \(detail.vad?.lastAnalysis.map { String(describing: $0.state) } ?? "Not measured") / \
                Isolation \(detail.isolation.map { String(describing: $0.state) } ?? "Not measured")
                """
            )
            if let age = detail.age {
                Text("Sender updated \(age)s ago\(detail.isStale ? " / Stale" : "")")
            }
        }
    }

    /// The participant's own stages stay framed while closed; opening adds their values.
    private func stages(_ member: GroupMember, isOpen: Bool) -> some View {
        let detail = presentation.peerDetail(for: member.id)
        return PipelineSequence {
            PipelineStepFrame(presentation.peerRTCReceiveStep(for: member, paths: detail.paths), showsDetail: isOpen)
            PipelineStepFrame(presentation.peerDecodeStep(for: member.id), showsDetail: isOpen)
            PipelineStepFrame(presentation.peerPlayoutStep(for: member.id), showsDetail: isOpen)
            PipelineStepFrame(presentation.peerBusStep(for: member.id, detail: detail),
                              code: AppAudioReceiver.peerBusID(for: member.id), showsDetail: isOpen) {
                PipelinePluginList(
                    stages: detail.effectStages, identifierPrefix: "receive-peer-effect-stage", showsValues: isOpen,
                    setting: EffectChainStage.isolationSetting(presentation.peerIsolationEnabled(for: member.id)))
            }
            .accessibilityIdentifier("receive-peer-bus")
        }
    }
}
