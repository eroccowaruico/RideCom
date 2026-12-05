import SwiftUI
import AudioCore
import SessionManager

struct LiveReceivePipelineView: View {
    @Bindable var viewModel: IntercomViewModel
    @Binding var expandedStage: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let input = DiagnosticsInput(viewModel, now: context.date.timeIntervalSince1970)
            pipeline(ReceivePipelinePresentation(input: input))
        }
    }

    private func pipeline(_ presentation: ReceivePipelinePresentation) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.medium) {
            PipelineTitle("Live RX Pipeline")
            DiagnosticsStatusRow(direction: "RX", steps: presentation.flowSteps)
                .accessibilityIdentifier("liveDiagnosticsVerdict-RX")
            PipelineSequence {
                PipelineStepFrame(presentation.rtcReceiveStep)
                DiagnosticsReceiveDetails(presentation: presentation, expandedStage: $expandedStage)
                PipelineStepFrame(presentation.receiveMixStep)
                ReceiveMixBusFrame(presentation: presentation)
                ReceiveOutputBusFrame(presentation: presentation)
                PipelineStepFrame(
                    presentation.outputStep,
                    isExpanded: Binding(
                        get: { expandedStage == "receive-output" },
                        set: { expandedStage = $0 ? "receive-output" : nil })
                ) {
                    let input = presentation.input
                    let stream = input.lastOutputStreamOperationReport?.snapshot
                    Text("Device: \(input.audioSessionSnapshot.currentOutput.name)")
                    if let format = stream?.actualHardwareFormat {
                        Text("Format: \(Int(format.sampleRate)) Hz / \(format.channelCount) channels")
                    }
                    let buffered = stream?.bufferedOutputDuration.map { String(format: "%.0f ms", $0 * 1000) }
                    Text(
                        """
                        Buffered: \(buffered ?? "Not measured") / \
                        Resets: \(stream?.playbackResetCount.map(String.init) ?? "Not measured")
                        """
                    )
                }
            }
        }
        .appDiagnosticsCardStyle()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("liveReceivePipelineView")
    }
}
