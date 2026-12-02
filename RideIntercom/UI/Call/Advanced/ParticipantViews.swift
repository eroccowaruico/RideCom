import SwiftUI
import RTC

struct LocalMicrophoneHeaderControl: View {
    let member: GroupMember
    let isMuted: Bool
    var canControlMicrophone = true
    let onToggleMute: () -> Void

    private var microphoneStateLabel: String {
        guard canControlMicrophone else { return "Control the microphone on your Watch" }
        return isMuted ? "Muted" : "Unmuted"
    }

    var body: some View {
        HStack(alignment: .center, spacing: AppSpacing.extraLarge) {
            VStack(alignment: .leading, spacing: AppSpacing.small) {
                HStack(alignment: .firstTextBaseline, spacing: AppSpacing.medium) {
                    Label {
                        Text(verbatim: "Input")
                            .font(AppTypography.subheadlineStrong)
                            .foregroundStyle(AppColorPalette.textPrimary)
                    } icon: {
                        Image(systemName: isMuted ? "mic.slash.fill" : "mic.fill")
                            .foregroundStyle(isMuted ? AppColorPalette.danger : AppColorPalette.textSecondary)
                    }

                    Text(verbatim: microphoneStateLabel)
                        .font(AppTypography.captionStrongMono)
                        .foregroundStyle(AppColorPalette.textPrimary)
                        .accessibilityIdentifier("localMicrophoneStateLabel")
                }

                VoiceMeterView(
                    level: isMuted ? 0 : member.voiceLevel,
                    peakLevel: isMuted ? 0 : member.voicePeakLevel,
                    isMuted: isMuted,
                    showsValueText: false
                )
                .accessibilityIdentifier("localMicrophoneMeter")
            }

            if canControlMicrophone {
                Button(action: onToggleMute) {
                    Image(systemName: "mic.slash")
                        .frame(width: AppSize.tapPrimary.width, height: AppSize.tapPrimary.height)
                }
                .appSecondaryButtonStyle()
                .modifier(AdvancedSelectedControlStyle(isSelected: isMuted, tint: AppColorPalette.danger))
                .accessibilityLabel(Text(verbatim: "Mute"))
                .accessibilityValue(Text(verbatim: microphoneStateLabel))
                .accessibilityAddTraits(isMuted ? .isSelected : [])
                .accessibilityIdentifier("localMicrophoneMuteButton")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Your microphone")
        .accessibilityValue(Text(verbatim: microphoneStateLabel))
        .accessibilityIdentifier("localMicrophoneHeaderControl")
    }
}

struct RemoteParticipantRowView: View {
    @Bindable var viewModel: IntercomViewModel
    let index: Int
    let member: GroupMember

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.large) {
            HStack(alignment: .top, spacing: AppSpacing.extraLarge) {
                DestinationAvatar(isGroup: false)
                VStack(alignment: .leading, spacing: AppSpacing.extraExtraSmall) {
                    Text(member.resolvedDisplayName)
                        .font(AppTypography.rowTitle)
                        .lineLimit(2)
                        .accessibilityIdentifier("participantName\(index)")

                    HStack(spacing: AppSpacing.medium) {
                        Image(systemName: connectionIconName)
                            .foregroundStyle(connectionIconColor)
                        Image(systemName: authIconName)
                            .foregroundStyle(authIconColor)
                    }
                    .font(AppTypography.footnoteStrong)
                    Text(statusSummary)
                        .font(AppTypography.caption)
                        .foregroundStyle(AppColorPalette.textSecondary)
                        .accessibilityIdentifier("participantStatusSummary\(index)")
                }

                Spacer()

                VStack(alignment: .trailing, spacing: AppSpacing.extraExtraSmall) {
                    Label(codecLabel, systemImage: audioPipelineIconName)
                        .font(AppTypography.caption)
                        .foregroundStyle(audioPipelineColor)

                }
                .accessibilityIdentifier("participantAudioPipelineState\(index)")
            }

            VStack(alignment: .leading, spacing: AppSpacing.large) {
                participantMeter
                participantOutputControls
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCallCardStyle()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(member.resolvedDisplayName)
        .accessibilityValue("\(statusSummary), \(codecLabel)")
    }

    private var participantMeter: some View {
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            Label {
                Text(verbatim: "Input")
            } icon: {
                Image(systemName: member.isMuted ? "mic.slash.fill" : "mic.fill")
            }
            .font(AppTypography.captionStrong)
            .foregroundStyle(member.isMuted ? AppColorPalette.danger : AppColorPalette.textSecondary)

            VoiceMeterView(
                level: member.isMuted ? 0 : member.voiceLevel,
                peakLevel: member.isMuted ? 0 : member.voicePeakLevel,
                // The implementation's values beside the bar: LEVEL n  PEAK n, or MUTED.
                isMuted: member.isMuted
            )
        }
        .accessibilityIdentifier("participantVoiceLevel\(index)")
    }

    private var participantOutputControls: some View {
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.small) {
                Label {
                    Text(verbatim: "Output")
                } icon: {
                    Image(systemName: "speaker.wave.2.fill")
                }
                .font(AppTypography.captionStrong)
                .foregroundStyle(AppColorPalette.textSecondary)

                Text(participantOutputPercentLabel)
                    .font(AppTypography.caption2Mono)
                    .foregroundStyle(AppColorPalette.textSecondary)
                    .accessibilityIdentifier("participantOutputValue\(index)")
            }

            Slider(
                value: Binding(
                    get: { Double(viewModel.remoteOutputVolume(for: member.id)) },
                    set: { viewModel.setRemoteOutputVolume(peerID: member.id, volume: Float($0)) }
                ),
                in: 0...1
            )
            .accessibilityLabel("\(member.resolvedDisplayName) Output")
            .accessibilityValue(participantOutputPercentLabel)
            .accessibilityIdentifier("participantOutputSlider\(index)")

            if viewModel.supportsSoundIsolation {
                Toggle(isOn: Binding(
                    get: { viewModel.isRemoteSoundIsolationEnabled(peerID: member.id) },
                    set: { viewModel.setRemoteSoundIsolationEnabled(peerID: member.id, enabled: $0) }
                )) {
                    Label {
                        Text(verbatim: "Isolate This Voice")
                    } icon: {
                        Image(systemName: "wand.and.sparkles")
                    }
                    .font(AppTypography.captionStrong)
                }
                .accessibilityLabel(Text(verbatim: "Isolate Voice From \(member.resolvedDisplayName)"))
                .accessibilityValue(viewModel.isRemoteSoundIsolationEnabled(peerID: member.id) ? "Enabled" : "Bypassed")
                .accessibilityIdentifier("participantVoiceIsolationToggle\(index)")
            }
        }
    }

    private var statusSummary: String {
        "\(member.connectionState.rawValue) / \(authenticationLabel) / \(member.audioPipelineState.rawValue)"
    }

    private var connectionIconName: String {
        switch member.connectionState {
        case .connected:
            "wifi"
        case .connecting:
            "wifi.exclamationmark"
        case .offline:
            "wifi.slash"
        }
    }

    private var connectionIconColor: Color {
        switch member.connectionState {
        case .connected:
            AppColorPalette.success
        case .connecting:
            AppColorPalette.warning
        case .offline:
            AppColorPalette.neutral
        }
    }

    private var authIconName: String {
        switch member.authenticationState {
        case .open:
            "lock.open"
        case .pending:
            "clock.badge.questionmark"
        case .authenticated:
            "checkmark.seal.fill"
        case .offline:
            "xmark.seal"
        }
    }

    private var authIconColor: Color {
        switch member.authenticationState {
        case .open:
            AppColorPalette.neutral
        case .pending:
            AppColorPalette.warning
        case .authenticated:
            AppColorPalette.success
        case .offline:
            AppColorPalette.danger
        }
    }

    private var authenticationLabel: String {
        switch member.authenticationState {
        case .open:
            "Open"
        case .pending:
            "Auth Pending"
        case .authenticated:
            "Auth OK"
        case .offline:
            "Auth Off"
        }
    }

    private var participantOutputPercentLabel: String {
        "Output \(Int(viewModel.remoteOutputVolume(for: member.id) * 100))%"
    }

    private var codecLabel: String {
        guard let codec = member.activeCodec else { return "--" }
        if codec == .pcm16 { return "PCM 16-bit" }
        if codec == .mpeg4AACELD || codec == .mpeg4AACELDv2 { return "AAC-ELD" }
        if codec == .opus { return "Opus" }
        return codec.rawValue
    }

    private var audioPipelineIconName: String {
        "cpu"
    }

    private var audioPipelineColor: Color {
        switch member.audioPipelineState {
        case .receiving:
            AppColorPalette.info
        case .playing:
            AppColorPalette.success
        case .received:
            AppColorPalette.warning
        case .idle:
            AppColorPalette.neutral
        }
    }
}

struct AdvancedSelectedControlStyle: ViewModifier {
    let isSelected: Bool
    let tint: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if isSelected {
            content.buttonStyle(.glassProminent).tint(tint)
        } else {
            content.buttonStyle(.glass)
        }
    }
}
