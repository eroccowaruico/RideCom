import SwiftUI
import AudioCore
import AudioMixer
import RTC
import SessionManager

extension PipelineStepState {
    var statusSymbol: String {
        switch self {
        case .passing: "checkmark.circle.fill"
        case .waiting: "pause.circle.fill"
        case .blocked: "xmark.octagon.fill"
        case .muted: "mic.slash.fill"
        case .idle: "circle.dashed"
        }
    }

    var statusText: String {
        switch self {
        case .passing: "Passing"
        case .waiting: "Waiting"
        case .blocked: "Blocked"
        case .muted: "Muted"
        case .idle: "Idle"
        }
    }

    var color: Color {
        switch self {
        case .passing:
            AppColorPalette.success
        case .waiting:
            AppColorPalette.warning
        case .blocked, .muted:
            AppColorPalette.danger
        case .idle:
            AppColorPalette.neutral
        }
    }
}

struct DiagnosticsStatusRow: View {
    let title: String
    let reason: String?
    let state: PipelineStepState

    init(_ title: String, reason: String?, state: PipelineStepState) {
        self.title = title
        self.reason = reason
        self.state = state
    }

    init(direction: String, steps: [PipelineStep]) {
        let verdict = PipelineVerdict(steps: steps)
        self.init("\(direction): \(verdict.text)", reason: verdict.reason, state: verdict.state)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.extraSmall) {
            Label {
                Text(verbatim: title).font(.headline)
            } icon: {
                PipelineStateDot(state: state)
            }
            if let reason {
                Text(verbatim: reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The idle state uses a dashed ring, alongside the state word.
struct PipelineStateDot: View {
    let state: PipelineStepState
    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 8
    var body: some View {
        Group {
            if state == .idle {
                Circle().strokeBorder(state.color, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
            } else {
                Circle().fill(state.color)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
