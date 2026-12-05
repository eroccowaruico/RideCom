import SwiftUI

// MARK: - Stage frames (design: 段の枠)
//
// Every stage, bus, plugin, route and participant is the same kind of frame. A child frame sits inside
// its parent; frames that run one after another stack top to bottom joined by a short line, and parallel
// frames branch off a line on the left. Order is read from position, nesting and lines alone.

extension EnvironmentValues {
    /// How deep a frame sits: frames alternate the card and nested surfaces.
    @Entry var pipelineFrameDepth = 0
}

enum PipelineFrameLayout {
    static let sequenceGap: CGFloat = AppSpacing.medium
    static let branchGap: CGFloat = AppSpacing.small
    static let lineWidth: CGFloat = 2
    /// The lines run through the middle of a frame's state symbol column.
    static let lineX: CGFloat = 12
    static let branchIndent: CGFloat = 16
    static let padding = EdgeInsets(top: AppSpacing.extraSmall, leading: AppSpacing.small,
                                    bottom: AppSpacing.small, trailing: AppSpacing.small)
    static let flow = AppColorPalette.info.opacity(0.55)
    static let idleOpacity = 0.6
}

/// The frame itself: an opaque surface with the card border, a stronger border where the flow stops,
/// and a dashed one while the stage is idle.
struct PipelineFrame<Content: View>: View {
    @Environment(\.pipelineFrameDepth) private var depth
    let state: PipelineStepState?
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppCornerRadius.card)
        VStack(alignment: .leading, spacing: AppSpacing.extraSmall) { content }
            .environment(\.pipelineFrameDepth, depth + 1)
            .padding(PipelineFrameLayout.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(depth.isMultiple(of: 2) ? AppColorPalette.cardSurface : AppColorPalette.panelSurface,
                        in: shape)
            .overlay { border(shape) }
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func border(_ shape: RoundedRectangle) -> some View {
        switch state {
        case .blocked?, .muted?:
            shape.strokeBorder(AppColorPalette.danger, lineWidth: PipelineFrameLayout.lineWidth)
        case .idle?:
            shape.strokeBorder(AppColorPalette.cardBorder,
                               style: StrokeStyle(lineWidth: AppBorderWidth.card, dash: [4, 3]))
        default:
            shape.strokeBorder(AppColorPalette.cardBorder, lineWidth: AppBorderWidth.card)
        }
    }
}

/// The heading of a frame: state symbol, name, the implementation's ID, and the state word.
struct PipelineFrameHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    var code: String?
    var state: PipelineStepState?
    var stateText: String?

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: AppSpacing.extraExtraSmall) {
                HStack(alignment: .firstTextBaseline, spacing: AppSpacing.extraSmall) { symbol; name }
                codeText
                word
            }
            .multilineTextAlignment(.leading)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.extraSmall) {
                symbol
                name
                codeText.layoutPriority(-1)
                Spacer(minLength: AppSpacing.small)
                word
            }
        }
    }

    @ViewBuilder private var symbol: some View {
        if let state {
            Image(systemName: state.statusSymbol)
                .font(AppTypography.caption)
                .foregroundStyle(state.color)
                .frame(minWidth: PipelineFrameValue.symbolWidth)
                .accessibilityHidden(true)
        }
    }

    private var name: some View {
        Text(verbatim: title)
            .font(AppTypography.captionStrong)
            .foregroundStyle(AppColorPalette.textPrimary)
            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
    }

    @ViewBuilder private var codeText: some View {
        if let code {
            Text(verbatim: code)
                .font(AppTypography.caption2.monospaced())
                .foregroundStyle(AppColorPalette.textTertiary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder private var word: some View {
        if let text = stateText ?? state?.statusText {
            Text(verbatim: text)
                .font(AppTypography.caption2.weight(.semibold))
                .foregroundStyle(AppColorPalette.textPrimary)
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
        }
    }
}

/// A value line under a frame's heading, lined up after the state symbol.
struct PipelineFrameValue: View {
    static let symbolWidth: CGFloat = 12
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text)
            .font(AppTypography.caption2Mono)
            .foregroundStyle(AppColorPalette.textSecondary)
            // A disclosure label centers wrapped lines; values keep their leading edge.
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : Self.symbolWidth + AppSpacing.extraSmall)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A step's heading and its value: a whole frame's summary, or a total shown inside a parent frame.
struct PipelineStepSummary: View {
    let step: PipelineStep
    var code: String?
    var showsDetail = true
    var accessibilityIdentifier: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.extraExtraSmall) {
            PipelineFrameHeader(title: step.title, code: code, state: step.state)
            if showsDetail { PipelineFrameValue(step.detail) }
        }
        .opacity(step.state == .idle ? PipelineFrameLayout.idleOpacity : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(step.package) \(step.title)")
        .accessibilityValue("\(step.state.statusText), \(step.detail)")
        .accessibilityIdentifier(accessibilityIdentifier ?? step.accessibilityIdentifier)
    }
}

/// One step as a frame. `more` holds the measurements a disclosure adds; `children` the frames inside.
struct PipelineStepFrame<More: View, Children: View>: View {
    let step: PipelineStep
    var code: String?
    var showsDetail = true
    var summaryIdentifier: String?
    var isExpanded: Binding<Bool>?
    @ViewBuilder let more: More
    @ViewBuilder let children: Children

    var body: some View {
        PipelineFrame(state: step.state) {
            if let isExpanded {
                DisclosureGroup(isExpanded: isExpanded) {
                    PipelineFrameDetails { more }
                } label: { summary }
            } else {
                summary
            }
            children
        }
        .id(step.id)
    }

    private var summary: some View {
        PipelineStepSummary(step: step, code: code, showsDetail: showsDetail || step.state.stopsFlow,
                            accessibilityIdentifier: summaryIdentifier)
    }
}

extension PipelineStepFrame where More == EmptyView {
    init(_ step: PipelineStep, code: String? = nil, showsDetail: Bool = true, summaryIdentifier: String? = nil,
         @ViewBuilder children: () -> Children) {
        self.init(step: step, code: code, showsDetail: showsDetail, summaryIdentifier: summaryIdentifier,
                  isExpanded: nil, more: { EmptyView() }, children: children)
    }
}

extension PipelineStepFrame where Children == EmptyView {
    init(_ step: PipelineStep, isExpanded: Binding<Bool>, @ViewBuilder more: () -> More) {
        self.init(step: step, isExpanded: isExpanded, more: more, children: { EmptyView() })
    }
}

extension PipelineStepFrame where More == EmptyView, Children == EmptyView {
    init(_ step: PipelineStep, showsDetail: Bool = true) {
        self.init(step: step, showsDetail: showsDetail, isExpanded: nil, more: { EmptyView() },
                  children: { EmptyView() })
    }
}

extension PipelineStepState {
    /// A stopped stage keeps its reason visible even inside a closed participant.
    var stopsFlow: Bool { self == .blocked || self == .muted }
}

/// The measurements a disclosure adds, in the value style.
struct PipelineFrameDetails<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.extraExtraSmall) { content }
            .font(AppTypography.caption2Mono)
            .foregroundStyle(AppColorPalette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, dynamicTypeSize.isAccessibilitySize
                     ? 0 : PipelineFrameValue.symbolWidth + AppSpacing.extraSmall)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
