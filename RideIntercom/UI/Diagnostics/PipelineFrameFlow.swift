import SwiftUI

/// Frames processed one after another: stacked top to bottom, each joined to the one above by a line.
struct PipelineSequence<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Group(subviews: content) { subviews in
            VStack(alignment: .leading, spacing: PipelineFrameLayout.sequenceGap) {
                ForEach(Array(subviews.enumerated()), id: \.element.id) { index, subview in
                    subview.overlay(alignment: .topLeading) {
                        if index > 0 {
                            PipelineFrameLayout.flow
                                .frame(width: PipelineFrameLayout.lineWidth, height: PipelineFrameLayout.sequenceGap)
                                .offset(x: PipelineFrameLayout.lineX - PipelineFrameLayout.lineWidth / 2,
                                        y: -PipelineFrameLayout.sequenceGap)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
    }
}

/// Parallel frames branching off a line on the left. When they merge, the line runs on past the
/// parent frame's bottom edge into the frame they merge into.
struct PipelineBranches<Content: View>: View {
    let merges: Bool
    @ViewBuilder let content: Content
    @ScaledMetric(relativeTo: .caption) private var branchY: CGFloat = 11

    var body: some View {
        Group(subviews: content) { subviews in
            VStack(alignment: .leading, spacing: PipelineFrameLayout.branchGap) {
                ForEach(Array(subviews.enumerated()), id: \.element.id) { index, subview in
                    let isLast = index == subviews.count - 1
                    subview
                        .padding(.leading, PipelineFrameLayout.branchIndent)
                        .background(alignment: .topLeading) {
                            PipelineBranchLine(
                                branchY: branchY, startsAtBranch: index == 0, endsAtBranch: isLast && !merges,
                                extendsBelow: isLast && merges
                                    ? PipelineFrameLayout.padding.bottom + AppBorderWidth.card : 0)
                            .stroke(PipelineFrameLayout.flow, lineWidth: PipelineFrameLayout.lineWidth)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                }
            }
        }
    }
}

private struct PipelineBranchLine: Shape {
    let branchY: CGFloat
    let startsAtBranch: Bool
    let endsAtBranch: Bool
    let extendsBelow: CGFloat

    func path(in rect: CGRect) -> Path {
        // In line with the parent's own joining line, so a merge runs straight on into the next frame.
        let lineX = rect.minX + PipelineFrameLayout.lineX - PipelineFrameLayout.padding.leading
        let tickY = rect.minY + branchY
        var path = Path()
        path.move(to: CGPoint(x: lineX, y: startsAtBranch ? tickY : rect.minY - PipelineFrameLayout.branchGap))
        path.addLine(to: CGPoint(x: lineX, y: endsAtBranch ? tickY : rect.maxY + extendsBelow))
        path.move(to: CGPoint(x: lineX, y: tickY))
        path.addLine(to: CGPoint(x: rect.minX + PipelineFrameLayout.branchIndent, y: tickY))
        return path
    }
}

/// A plugin as a frame: the implementation's state, the user's setting where one exists, and whether
/// it handled packets.
struct PipelinePluginFrame: View {
    let stage: EffectChainStage
    var setting: Bool?
    var showsValues = true

    var body: some View {
        let runtime = stage.runtimeState ?? stage.state.statusText
        PipelineFrame(state: stage.state) {
            VStack(alignment: .leading, spacing: AppSpacing.extraExtraSmall) {
                PipelineFrameHeader(title: stage.name, code: stage.id, state: stage.state, stateText: runtime)
                if showsValues {
                    PipelineFrameValue(stage.detail)
                    if let setting { PipelineFrameKeyValue(key: "Setting", value: setting ? "On" : "Off") }
                    PipelineFrameKeyValue(key: "Processing", value: stage.processingDetail)
                }
            }
            .opacity(stage.state == .idle ? PipelineFrameLayout.idleOpacity : 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(stage.name)
        .accessibilityValue(([runtime, stage.package, stage.detail]
            + (setting.map { ["Setting \($0 ? "On" : "Off")"] } ?? [])
            + ["Processing \(stage.processingDetail)"]).joined(separator: ", "))
    }
}

/// A bus's plugins in the order the package registered them.
struct PipelinePluginList: View {
    let stages: [EffectChainStage]
    let identifierPrefix: String
    var showsValues = true
    var setting: (EffectChainStage) -> Bool? = { _ in nil }

    var body: some View {
        PipelineSequence {
            if stages.isEmpty {
                PipelineFrameValue("No effects")
            }
            ForEach(stages) { stage in
                PipelinePluginFrame(stage: stage, setting: setting(stage), showsValues: showsValues)
                    .accessibilityIdentifier("\(identifierPrefix)-\(stage.id)")
            }
        }
    }
}

struct PipelineFrameKeyValue: View {
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.small) {
            Text(verbatim: key).foregroundStyle(AppColorPalette.textTertiary)
            Text(verbatim: value).foregroundStyle(AppColorPalette.textSecondary)
        }
        .font(AppTypography.caption2Mono)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, PipelineFrameValue.symbolWidth + AppSpacing.extraSmall)
    }
}

/// The small heading above a direction's verdict and frames.
struct PipelineTitle: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(verbatim: title)
            .font(AppTypography.caption2.weight(.bold))
            .textCase(.uppercase)
            .foregroundStyle(AppColorPalette.textSecondary)
            .accessibilityAddTraits(.isHeader)
    }
}
