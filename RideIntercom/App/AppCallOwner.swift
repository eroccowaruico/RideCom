import AuthenticationServices
#if os(iOS)
import CallControl
#endif
import Foundation
import Observation
#if os(macOS) && DEBUG
import Logging

enum MacInternetServiceVerification {
    static var isRequested: Bool {
        CommandLine.arguments.contains("--ridecom-check-internet-service")
    }
}
#endif

/// The app and system actions share the same account and call model.
@MainActor @Observable
final class AppCallOwner: CallSurfaceActions {
    let widgetDestinations: WidgetDestinationPublisher
    let liveActivities: CallLiveActivityPresenter
    var systemSurfaceIsForeground = false {
        didSet {
            refreshInvitationDeliveryForegroundState()
            if systemSurfaceIsForeground {
                if viewModel?.usesPreviewTrial != true { backupSession?.refreshIfUnavailable() }
                viewModel?.callRelationshipBackupSync?.request(checkForRemovals: true)
                viewModel?.requestDirectRestoreDeviceSync()
                viewModel?.callRelationshipSync.resumeDirectRestore?()
            }
        }
    }
    let account: AppleAccountSession
    let notificationBridge = AppNotificationBridge()
    var viewModel: IntercomViewModel?
    var callPresentationID: UUID?
    /// Asks the window to show the Users list (a notification whose sender could not be resolved).
    var usersPresentationID: UUID?
    var groupsPresentationID: UUID?
    @ObservationIgnored private let makeViewModel: @MainActor (AppleAccountSession) -> IntercomViewModel?
    @ObservationIgnored private let makePreviewViewModel: (@MainActor (AppleAccountSession) -> IntercomViewModel?)?
    @ObservationIgnored private let trialDistribution: @MainActor (IntercomViewModel) -> StoreDistributionAccess
    @ObservationIgnored private let backupSession: CloudKitCallRelationshipBackupSession?
    @ObservationIgnored private let directRestoreDeviceClient: InternetAccountClient?
    @ObservationIgnored private var credentialRevocationObserver: NSObjectProtocol?
    #if os(macOS) && DEBUG
    @ObservationIgnored private var didRequestInternetServiceCheck = false
    #endif
    #if os(iOS)
    let savedCommunicationBackgroundRefresh = SavedCommunicationBackgroundRefresh()
    var watchBridge: WatchPhoneBridge?
    @ObservationIgnored var preparedTestGroupCredentials: [UUID: Data] = [:]
    @ObservationIgnored var backgroundTestCallReference: CallReference?
    @ObservationIgnored var backgroundTestCallStart: BackgroundTestCallStart?
    #endif

    init(
        account: AppleAccountSession, viewModel: IntercomViewModel?,
        liveActivityDriver: (any CallLiveActivityDriving)? = nil,
        widgetDestinationStore: WidgetDestinationStore = .system,
        backupSession: CloudKitCallRelationshipBackupSession? = nil,
        directRestoreDeviceClient: InternetAccountClient? = nil,
        makePreviewViewModel: (@MainActor (AppleAccountSession) -> IntercomViewModel?)? = nil,
        trialDistribution: @escaping @MainActor (IntercomViewModel) -> StoreDistributionAccess = {
            $0.storeAccess.distributionAccess
        },
        makeViewModel: @escaping @MainActor (AppleAccountSession) -> IntercomViewModel? = IntercomViewModel
            .makeForCurrentProcess
    ) {
        widgetDestinations = WidgetDestinationPublisher(store: widgetDestinationStore)
        liveActivities = CallLiveActivityPresenter(driver: liveActivityDriver ?? SystemCallLiveActivityDriver())
        self.makeViewModel = makeViewModel
        self.makePreviewViewModel = makePreviewViewModel
        self.trialDistribution = trialDistribution
        self.backupSession = backupSession
        self.directRestoreDeviceClient = directRestoreDeviceClient
        self.account = account
        self.viewModel = viewModel
        credentialRevocationObserver = NotificationCenter.default.addObserver(
            forName: ASAuthorizationAppleIDProvider.credentialRevokedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.account.revoke() }
        }
        observeAccountAccess()
        observeSystemSurfaces()
        observeWidgetDestinations()
        bindCallRelationshipServices()
    }
    deinit {
        if let credentialRevocationObserver { NotificationCenter.default.removeObserver(credentialRevocationObserver) }
    }

    private func observeAccountAccess() {
        withObservationTracking {
            _ = account.accessID
            _ = account.userID
            _ = account.deletion.blocksSignIn
            _ = account.storageUnavailable
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.synchronizeAccountModel()
                self?.observeAccountAccess()
            }
        }
    }

    private func synchronizeAccountModel() {
        guard viewModel?.accountAccessID != account.accessID || viewModel?.accountUserID != account.userID
                || account.deletion.blocksSignIn else { return }
        retireViewModel()
        guard !account.storageUnavailable, !account.deletion.blocksSignIn, account.userID != nil else { return }
        viewModel = makeViewModel(account)
        bindCallRelationshipServices()
        refreshInvitationDeliveryForegroundState()
    }

    private func retireViewModel() {
        #if os(iOS)
        preparedTestGroupCredentials.removeAll()
        backgroundTestCallReference = nil
        backgroundTestCallStart = nil
        defer { savedCommunicationBackgroundRefresh.accountDidChange() }
        #endif
        backupSession?.bind(to: nil)
        viewModel?.stopCallRelationshipBackup()
        viewModel?.stopDirectRestoreDeviceSync()
        viewModel?.stopGroupDeliverySync()
        viewModel?.notifications.stop()
        viewModel?.stopCallAccessObservation()
        viewModel?.storeAccess.stop()
        viewModel?.disconnect()
        viewModel?.automaticInternetEnrollment.task?.cancel()
        viewModel?.internetCheckGeneration = UUID()
        viewModel?.isRetired = true
        viewModel = nil
    }

    var internetTrialEnvironment: InternetTrialEnvironment {
        viewModel?.usesPreviewTrial == true ? .preview : .production
    }

    var showsInternetTrialEnvironment: Bool {
        guard makePreviewViewModel != nil, let model = viewModel else { return false }
        return model.usesPreviewTrial || trialDistribution(model) == .testDistribution
    }

    var canSwitchInternetTrialEnvironment: Bool {
        viewModel?.interfaceMode == .advanced && canChangeTestConnection
    }

    var canChangeTestConnection: Bool {
        guard showsInternetTrialEnvironment, let model = viewModel, model.canStartCalls else { return false }
        return model.activeGroupID == nil && !model.hasAnyActiveGroupConnection
            && model.callMicrophonePermissionRequest == nil && model.automaticInternetEnrollment.waitingCall == nil
            && model.contactInvitationSession == nil
            && model.automaticInternetEnrollment.task == nil && !model.isCheckingInternet
            && !model.audioCheckPhase.isInProgress
    }

    func setInternetTrialEnvironment(_ environment: InternetTrialEnvironment) {
        guard canSwitchInternetTrialEnvironment else { return }
        _ = changeTestConnection(environment)
    }

    @discardableResult
    func changeTestConnection(_ environment: InternetTrialEnvironment) -> Bool {
        guard canChangeTestConnection, let mode = viewModel?.interfaceMode else { return false }
        if environment == internetTrialEnvironment { return true }
        guard let makePreviewViewModel else { return false }
        let next = environment == .preview ? makePreviewViewModel(account) : makeViewModel(account)
        guard let next else { return false }
        retireViewModel()
        viewModel = next
        next.setInterfaceMode(mode)
        bindCallRelationshipServices()
        refreshInvitationDeliveryForegroundState()
        Task { [weak self, weak next] in
            guard let self, let next, viewModel === next else { return }
            await refreshAccountForForeground()
        }
        return true
    }

    func verifiedTrialModel() async throws -> IntercomViewModel {
        guard let model = viewModel, model.hasCurrentAccountAccess else {
            throw CallIntentError.unavailable("Sign in with Apple in RideCom first.")
        }
        if trialDistribution(model) != .testDistribution { await model.storeAccess.refresh() }
        guard viewModel === model, model.canStartCalls, trialDistribution(model) == .testDistribution,
              !Task.isCancelled else {
            throw CallIntentError.unavailable("A verified RideCom test distribution is required.")
        }
        return model
    }

    private func bindCallRelationshipServices() {
        guard viewModel?.usesPreviewTrial != true else { return }
        backupSession?.bind(to: viewModel)
        if let directRestoreDeviceClient { viewModel?.startDirectRestoreDeviceSync(using: directRestoreDeviceClient) }
    }

    private func refreshInvitationDeliveryForegroundState() {
        viewModel?.setGroupDeliveryForeground(systemSurfaceIsForeground)
        if systemSurfaceIsForeground { viewModel?.resumeSavedInvitationReplies() }
    }

    func refreshAccountForForeground() async {
        account.reloadSavedSignIn()
        synchronizeAccountModel()
        viewModel?.resumeSuspendedContactInvitation()
        await account.refresh()
        synchronizeAccountModel()
        guard let model = viewModel, model.hasCurrentAccountAccess else { return }
        model.reconcileAutomaticInternetEnrollment(executionOpportunity: true)
        async let purchases: Void = model.storeAccess.refresh()
        async let notifications: Void = model.startNotifications()
        _ = await (purchases, notifications)
    }

    #if os(macOS) && DEBUG
    func runInternetServiceCheckIfRequested() async {
        guard MacInternetServiceVerification.isRequested, !didRequestInternetServiceCheck else { return }
        didRequestInternetServiceCheck = true

        let model = viewModel
        let previousCheckID = model?.internetServiceCheckResult?.id
        await model?.checkInternetService()
        let result = model?.internetServiceCheckResult
        let outcome = result?.id == previousCheckID ? "not-run" : result?.outcome.rawValue ?? "not-run"
        #if RIDEINTERCOM_VALIDATION
        let event = "app.internetService.validationChecked"
        #else
        let event = "app.internetService.checked"
        #endif
        AppLoggers.app.info("\(event)", metadata: .event(event, ["outcome": "\(outcome)"]))
    }
    #endif

    var needsSavedCommunicationBackgroundRefresh: Bool {
        viewModel?.needsSavedCommunicationBackgroundRefresh == true
    }

    func refreshSavedCommunicationInBackground() async -> Bool {
        guard !Task.isCancelled else { return false }
        let access = account.accessID
        account.reloadSavedSignIn()
        synchronizeAccountModel()
        guard account.accessID == access, let viewModel, viewModel.hasCurrentAccountAccess else { return false }
        return await viewModel.refreshSavedCommunicationInBackground()
    }

    func prepareForBackgroundCallAction() async throws {
        let previousUserID = account.userID
        let previousAccessID = account.accessID
        account.reloadSavedSignIn()
        if previousUserID != nil, account.userID != previousUserID || account.accessID != previousAccessID {
            throw CallIntentError.unavailable("This sign-in has ended. Open your current account to continue.")
        }
        guard !account.storageUnavailable, !account.deletion.blocksSignIn, !account.isSigningIn,
              let userID = account.userID else {
            throw CallIntentError.unavailable(account.message ?? "Sign in with Apple in RideCom first.")
        }
        let accessID = account.accessID
        synchronizeAccountModel()
        let model = try callModel()
        let reference = model.currentCallReference
        await account.refresh()
        guard !Task.isCancelled, account.userID == userID, account.accessID == accessID,
              !account.storageUnavailable, !account.deletion.blocksSignIn, !account.isSigningIn else {
            throw CallIntentError.unavailable("This sign-in has ended. Open your current account to continue.")
        }
        guard viewModel === model, model.currentCallReference == reference else {
            throw CallIntentError.unavailable(
                "The displayed call has ended or changed. Open RideCom to check your current call.")
        }
        guard model.canStartCalls else {
            throw CallIntentError.unavailable(model.groupStorageNotice ?? "Sign in with Apple in RideCom first.")
        }
        if model.groupStorageIssue == .unavailable, model.activeGroupID == nil { model.reloadSavedGroups() }
    }
}
