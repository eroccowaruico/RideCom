#if os(macOS)
import AppKit
#else
import UIKit
#endif
import AppIntents
import Foundation
import Logging
import SwiftUI

@main
struct RideIntercomApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var callOwner: AppCallOwner
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(RideIntercomApplicationDelegate.self) private var appDelegate
    #else
    @UIApplicationDelegateAdaptor(RideIntercomApplicationDelegate.self) private var appDelegate
    #endif

    init() {
        #if os(macOS) && DEBUG && !RIDEINTERCOM_VALIDATION
        MacProductionTrialInvitation.runIfRequested()
        MacProductionTrialCall.requireSingleInstance()
        #endif
        RideIntercomLogging.bootstrap()
        #if os(macOS) && DEBUG && RIDEINTERCOM_VALIDATION
        if let owner = MacStandaloneCallTrial.makeOwnerIfRequested() {
            _callOwner = State(initialValue: owner)
            return
        }
        #endif
        let account = AppleAccountSession.makeForCurrentProcess()
        #if os(iOS)
        let owner = AppCallOwner(
            account: account, viewModel: IntercomViewModel.makeForCurrentProcess(accountSession: account),
            makePreviewViewModel: IntercomViewModel.makeForPreviewTrial)
        #else
        let owner = AppCallOwner(
            account: account, viewModel: IntercomViewModel.makeForCurrentProcess(accountSession: account))
        #endif
        #if DEBUG && RIDEINTERCOM_VALIDATION
        AppleAccountFixture.stageLegacyContactInvitationIfRequested(owner.viewModel)
        #if os(iOS)
        AppleAccountFixture.observeGroupDeliveryReceiptIfRequested(owner.viewModel)
        #endif
        #endif
        _callOwner = State(initialValue: owner)
        owner.notificationBridge.bind(to: owner)
        appDelegate.notificationBridge = owner.notificationBridge
        #if os(iOS)
        owner.savedCommunicationBackgroundRefresh.owner = owner
        appDelegate.savedCommunicationBackgroundRefresh = owner.savedCommunicationBackgroundRefresh
        if SystemSurfaceScope.permitsSystemAccess { InvitationBackgroundTransfer.shared.bind(to: owner) }
        #endif
        #if os(iOS) && (DEBUG || RIDEINTERCOM_VALIDATION)
        owner.watchBridge = WatchPhoneBridge(owner: owner)
        owner.watchBridge?.activate()
        #endif
        AppDependencyManager.shared.add(dependency: owner)
        AppDependencyManager.shared.add(dependency: owner as any CallSurfaceActions)
        #if os(iOS)
        TestCallConsole.startIfRequested(in: owner)
        #endif
        AppLoggers.app.info(
            "app.lifecycle.started",
            metadata: .event("app.lifecycle.started", [
                "operationID": "\(UUID().uuidString)"
            ])
        )
    }

    var body: some Scene {
        #if os(macOS)
        appDelegate.openMainWindow = {
            openWindow(id: SingleWindowPolicy.mainWindowID)
        }
        return macScenes
        #else
        return WindowGroup {
            ContentView(owner: callOwner)
                .environment(\.callLiveActivityPresenter, callOwner.liveActivities)
                #if DEBUG && RIDEINTERCOM_VALIDATION
                .task { BackgroundCallValidationObservation.startMutedGroupIfRequested(in: callOwner) }
                #endif
                    .onChange(of: scenePhase, initial: true) { _, phase in
                        callOwner.systemSurfaceIsForeground = phase == .active
                        if phase != .inactive {
                            callOwner.savedCommunicationBackgroundRefresh.setInBackground(phase == .background)
                        }
                    }
        }
        #endif
    }

    #if os(macOS)
    @ViewBuilder
    private var macMainContent: some View {
        #if DEBUG && RIDEINTERCOM_VALIDATION
        if MacStandaloneCallTrial.isRequested {
            EmptyView()
        } else {
            regularMacMainContent
        }
        #else
        regularMacMainContent
        #endif
    }

    private var regularMacMainContent: some View {
        ContentView(owner: callOwner)
            .environment(\.callLiveActivityPresenter, callOwner.liveActivities)
            .onChange(of: scenePhase, initial: true) { _, phase in
                callOwner.systemSurfaceIsForeground = phase == .active
            }
            .onAppear { SingleWindowPolicy.enforce() }
            .frame(minWidth: AppSize.macWindowMinimum.width, minHeight: AppSize.macWindowMinimum.height)
    }

    @SceneBuilder
    private var macScenes: some Scene {
        WindowGroup(id: SingleWindowPolicy.mainWindowID) {
            macMainContent
        }
        .defaultSize(AppSize.macWindowDefault)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                EmptyView()
            }
            CallCommands(owner: callOwner)
        }
        MenuBarExtra(isInserted: Binding(
            get: { callOwner.isMenuBarInserted }, set: { callOwner.viewModel?.setMenuBarEnabled($0) })) {
            MenuBarCallView(owner: callOwner)
        } label: {
            // The app glyph identifies RideCom next to other menu bar items; a muted call
            // shows the microphone state instead.
            if callOwner.currentLivePresentation?.isMuted == true {
                Image(systemName: "mic.slash").accessibilityLabel("RideCom")
            } else {
                // The bubble layer stays translucent so the road shows through, as in the app icon.
                Image("ridecom.glyph").symbolRenderingMode(.hierarchical).accessibilityLabel("RideCom")
            }
        }
        .menuBarExtraStyle(.menu)
    }
    #endif
}
