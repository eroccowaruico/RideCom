import SwiftUI
import Codec
import AudioCore
import SessionManager
import VADGate
import RTC

struct LiveTransmitPipelineView: View {
    @Bindable var viewModel: IntercomViewModel
    @Binding var expandedStage: String?
    var localDispatch: RTCOutboundAudioDispatch?

    var body: some View {
        let input = DiagnosticsInput(viewModel, localDispatch: localDispatch)
        let presentation = TransmitPipelinePresentation(input: input)
        VStack(alignment: .leading, spacing: AppSpacing.medium) {
            PipelineTitle("Live TX Pipeline")
            DiagnosticsStatusRow(direction: "TX", steps: presentation.flowSteps)
                .accessibilityIdentifier("liveDiagnosticsVerdict-TX")
            PipelineSequence {
                PipelineStepFrame(presentation.sessionStep, isExpanded: expanded(presentation.sessionStep.id)) {
                    if let report = viewModel.lastAudioSessionConfigurationReport {
                        Text(
                            """
                            Requested: \(String(describing: report.requestedConfiguration.mode)) / Resolved: \
                            \(String(describing: report.resolvedConfiguration.mode))
                            """
                        )
                        Text(
                            """
                            Unsupported: \
                            \(report.unsupportedSettings.isEmpty ? "None reported" : report.unsupportedSettings.map {
                                String(describing: $0)
                            }.joined(separator: ", "))
                            """
                        )
                    } else { Text("Not measured") }
                }
                PipelineStepFrame(presentation.inputStreamStep, isExpanded: expanded(presentation.inputStreamStep.id)) {
                    Text("Device: \(viewModel.audioSessionSnapshot.currentInput.name) / frames/s: Not measured")
                    if let snapshot = viewModel.lastInputStreamOperationReport?.snapshot {
                        Text(
                            """
                            Hardware: \(Int(snapshot.actualHardwareFormat.sampleRate)) Hz / \
                            \(snapshot.actualHardwareFormat.channelCount) channels / frames: \
                            \(snapshot.processedFrameCount)
                            """
                        )
                    } else { Text("Hardware format: Not measured") }
                }
                // Voice Isolation runs before VAD, in its own bus.
                PipelineStepFrame(presentation.isolationStep, code: AppAudioTransmitter.isolationBusID) {
                    PipelinePluginList(
                        stages: presentation.transmitIsolationStages, identifierPrefix: "pipeline-isolation-stage",
                        setting: EffectChainStage.isolationSetting(input.isolationSettings.transmitEnabled))
                }
                PipelineStepFrame(presentation.vadStep, isExpanded: expanded(presentation.vadStep.id)) {
                    Text(presentation.voiceActivityAnalysis.map {
                        String(format: "Input %.1f dBFS / Noise floor %.1f dBFS / Threshold %.1f dBFS / Gain %.2f",
                               $0.rmsDBFS, $0.noiseFloorDBFS, $0.speechThresholdDBFS, $0.gain)
                    } ?? "Input level: Not measured")
                }
                PipelineStepFrame(presentation.mixerBusStep, code: "tx-bus") {
                    PipelinePluginList(stages: presentation.transmitEffectStages,
                                       identifierPrefix: "pipeline-effect-stage")
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("pipeline-effects-step")
                }
                PipelineStepFrame(presentation.codecStep, isExpanded: expanded(presentation.codecStep.id)) {
                    let report = viewModel.codecRuntimeReport
                    Text(
                        """
                        Requested: \(report.requestedConfiguration.codec.rawValue) / Applied: \
                        \(report.activeConfiguration.codec.rawValue) / \
                        \(Int(report.activeConfiguration.format.sampleRate)) Hz / \
                        \(report.activeConfiguration.activeBitRate.map(String.init) ?? "Not measured") bps
                        """
                    )
                    if let count = presentation.encodedAudioPacketCount {
                        Text("Encoded audio packets: \(count)")
                    } else {
                        Text("Encoded audio packets: Not measured")
                    }
                }
                PipelineStepFrame(presentation.rtcStep) {
                    DiagnosticsTransmitRoutes(presentation: presentation)
                }
            }
        }
        .appDiagnosticsCardStyle()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("liveTransmitPipelineView")
    }

    private func expanded(_ id: String) -> Binding<Bool> {
        Binding(get: { expandedStage == id }, set: { expandedStage = $0 ? id : nil })
    }
}
