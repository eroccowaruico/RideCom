import SwiftUI
import AudioCore
import AudioMixer
import RTC
import SessionManager

/// The RX Master frame: the merged bus, its level, the master effects' total, and the plugins it runs.
struct ReceiveMixBusFrame: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let presentation: ReceivePipelinePresentation

    var body: some View {
        let step = presentation.outputBusStep
        PipelineStepFrame(presentation.outputBusStep, code: AppAudioReceiver.mixBusID,
                          summaryIdentifier: "\(step.accessibilityIdentifier)-summary") {
            meter(presentation.receiveOutputMix)
            PipelineStepSummary(step: presentation.outputEffectChainStep)
            PipelinePluginList(
                stages: presentation.mixBusEffectStages, identifierPrefix: "receive-master-effect-stage",
                setting: EffectChainStage.isolationSetting(presentation.input.isolationSettings.receiveMixEnabled))
        }
        .accessibilityIdentifier(step.accessibilityIdentifier)
    }

    private func meter(_ outputMix: ReceiveOutputMixSnapshot) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AppSpacing.extraSmall))
            : AnyLayout(HStackLayout(alignment: .center, spacing: AppSpacing.small))
        return layout {
            VoiceMeterView(
                level: outputMix.isMuted ? 0 : outputMix.outputLevel,
                peakLevel: outputMix.isMuted ? 0 : outputMix.outputPeakLevel,
                isMuted: outputMix.isMuted,
                showsValueText: false
            )
            .frame(width: 72)
            Text(verbatim: outputMix.isMuted ? "OUT muted" : "RX \(outputMix.receivedFrameCount)")
                .font(AppTypography.caption2Mono)
                .foregroundStyle(AppColorPalette.textSecondary)
        }
        .padding(.leading, dynamicTypeSize.isAccessibilitySize
                 ? 0 : PipelineFrameValue.symbolWidth + AppSpacing.extraSmall)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Receive mix down to master")
        .accessibilityValue("\(outputMix.sourceBusCount) peer buses, received \(outputMix.receivedFrameCount)")
        .accessibilityIdentifier("receive-master-mix-card")
    }
}

/// The rx-output bus after RX Master: it reports no state of its own, only the plugins it runs.
struct ReceiveOutputBusFrame: View {
    let presentation: ReceivePipelinePresentation

    var body: some View {
        PipelineFrame(state: nil) {
            PipelineFrameHeader(title: AppAudioReceiver.outputBusID)
                .accessibilityAddTraits(.isHeader)
            PipelinePluginList(stages: presentation.outputBusEffectStages,
                               identifierPrefix: "receive-master-effect-stage")
        }
        .accessibilityIdentifier("receive-output-bus")
    }
}
