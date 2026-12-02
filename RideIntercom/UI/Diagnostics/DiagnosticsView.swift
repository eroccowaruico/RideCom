import SwiftUI
import RTC

private enum DiagnosticsPage: String, CaseIterable, Identifiable {
    case transmit = "TX", receive = "RX", network = "Network", applied = "Applied"
    var id: String { rawValue }
}

struct DiagnosticsView: View {
    @Bindable var viewModel: IntercomViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var page: DiagnosticsPage = .transmit
    @State private var expandedStage: String?
    @State private var outboundObservation: (generation: UUID, dispatch: RTCOutboundAudioDispatch?)?

    var body: some View {
        VStack(spacing: AppSpacing.large) {
            pageSelector
                .padding(.horizontal, AppSpacing.screen)
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                ScrollView {
                    GlassEffectContainer(spacing: AppSpacing.large) {
                        VStack(spacing: AppSpacing.large) {
                            pausedCallNotice
                            pageContent
                        }
                        .frame(maxWidth: AppSize.singleColumnMaxWidth)
                        .frame(maxWidth: .infinity)
                        .padding(AppSpacing.large)
                    }
                }
                .accessibilityIdentifier("diagnosticsScrollView")
                .id(page)
            }
        }
        .screenBackground(AppColorPalette.listScreenBackground)
        .onAppear {
            viewModel.isDiagnosticsVisible = true
            viewModel.publishRuntimePackageReports(force: true)
        }
        .onDisappear { viewModel.isDiagnosticsVisible = false }
        .task(id: observationGeneration) {
            guard let generation = observationGeneration else {
                outboundObservation = nil
                return
            }
            await observeOutboundAudio(generation: generation)
        }
    }

    private var observationGeneration: UUID? {
        guard scenePhase == .active, viewModel.isAudioReady, let groupID = viewModel.activeGroupID,
              groupID == viewModel.selectedGroup?.id else { return nil }
        return viewModel.connectionGeneration
    }

    private var localDispatch: RTCOutboundAudioDispatch? {
        guard let outboundObservation, outboundObservation.generation == observationGeneration else { return nil }
        return outboundObservation.dispatch
    }

    private func observeOutboundAudio(generation: UUID) async {
        while !Task.isCancelled {
            let dispatch = await viewModel.callSession.lastOutboundAudioDispatch()
            guard !Task.isCancelled, observationGeneration == generation else { return }
            if outboundObservation?.generation != generation || outboundObservation?.dispatch != dispatch {
                outboundObservation = (generation, dispatch)
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    // At accessibility text sizes, a list gives every page label room to use the chosen font size.
    @ViewBuilder private var pageSelector: some View {
        #if os(iOS)
        if dynamicTypeSize.isAccessibilitySize {
            NavigationLink {
                DiagnosticsPageSelection(page: $page)
            } label: {
                LabeledContent("Diagnostics", value: page.rawValue)
            }
            .accessibilityIdentifier("diagnosticsPagePicker")
        } else {
            pagePicker.pickerStyle(.segmented).labelsHidden()
        }
        #else
        pagePicker.pickerStyle(.segmented).labelsHidden()
        #endif
    }

    @ViewBuilder private var pageContent: some View {
        switch page {
        case .transmit:
            LiveTransmitPipelineView(viewModel: viewModel, expandedStage: $expandedStage, localDispatch: localDispatch)
        case .receive:
            LiveReceivePipelineView(viewModel: viewModel, expandedStage: $expandedStage)
        case .network:
            DiagnosticsNetworkView(viewModel: viewModel)
        case .applied:
            DiagnosticsAppliedView(viewModel: viewModel)
        }
    }

    @ViewBuilder private var pausedCallNotice: some View {
        if let pause = DiagnosticsInput.pausedCall(from: viewModel) {
            GroupBox {
                DiagnosticsStatusRow(pause.status, reason: pause.reason, state: .waiting)
                    .accessibilityIdentifier("diagnosticsPausedCall")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var pagePicker: some View {
        Picker("Diagnostics", selection: $page) {
            ForEach(DiagnosticsPage.allCases) { item in Text(item.rawValue).tag(item) }
        }
        .accessibilityIdentifier("diagnosticsPagePicker")
    }
}

#if os(iOS)
private struct DiagnosticsPageSelection: View {
    @Binding var page: DiagnosticsPage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(DiagnosticsPage.allCases) { item in
            Button {
                page = item
                dismiss()
            } label: {
                HStack {
                    Text(item.rawValue)
                    Spacer()
                    if page == item { Image(systemName: "checkmark") }
                }
            }
        }
        .navigationTitle("Diagnostics")
        .accessibilityIdentifier("diagnosticsPageSelection")
    }
}
#endif
