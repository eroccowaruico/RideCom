import AVFoundation
import AVFAudio
import Codec
import CryptoKit
import Foundation
import Logging
import Network
import OSLog
import RTC
import SessionManager
import VADGate

extension IntercomViewModel {
    // AVAudioSession is process-wide; account changes retain its activation ordering.
    private static let processAudioSessionManager = SessionManager.AudioSessionManager()

    static func makeForCurrentProcess(accountSession: AppleAccountSession) -> IntercomViewModel? {
        makeForCurrentProcess(accountSession: accountSession, usesPreviewTrial: false)
    }

    static func makeForPreviewTrial(accountSession: AppleAccountSession) -> IntercomViewModel? {
        makeForCurrentProcess(accountSession: accountSession, usesPreviewTrial: true)
    }

    private static func makeForCurrentProcess(
        accountSession: AppleAccountSession, usesPreviewTrial: Bool
    ) -> IntercomViewModel? {
        guard let userID = accountSession.userID else { return nil }
        let base = Bundle.main.object(forInfoDictionaryKey: "StorageNamespace") as? String ?? "RideIntercom"
        let namespace = AppleAccountSession.storageNamespace(
            base: usesPreviewTrial ? base + ".PreviewTrial" : base, userID: userID)
        guard let defaults = UserDefaults(suiteName: namespace) else { return nil }
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(namespace, isDirectory: true).appendingPathComponent("Groups", isDirectory: true)
        let localMemberIdentityStore = UserDefaultsLocalMemberIdentityStore(defaults: defaults)
        #if DEBUG && RIDEINTERCOM_VALIDATION
        #if targetEnvironment(simulator)
        NotificationResponseFixture.prepare(defaults: defaults, directory: directory)
        TrialTransmissionDeadline.prepareLoopbackIdentity(defaults: defaults)
        #endif
        // UI fixtures start signed in with a name, except the test that checks the name prompt.
        let environment = ProcessInfo.processInfo.environment
        if namespace.hasPrefix("RideIntercom.Validation."), environment["RIDEINTERCOM_ACCOUNT_FIXTURE"] != nil,
           environment["RIDEINTERCOM_NAME_PROMPT"] != "1", !localMemberIdentityStore.loadOrCreate().hasChosenName {
            localMemberIdentityStore.saveDisplayName(localMemberIdentityStore.loadOrCreate().displayName)
        }
        let groupStore = AppleAccountFixture.groupStore(directory: directory, namespace: namespace)
        let callAccessNow = AppleAccountFixture.groupInvitationClock(namespace: namespace)
        #else
        let groupStore = FileGroupStore(directory: directory)
        let callAccessNow: @MainActor () -> Date = Date.init
        #endif
        let groupRepository = GroupRepository(
            store: groupStore, credentials: KeychainGroupCredentialStore(namespace: namespace)
        )
        let (callSession, internetSettingsStore) = callInfrastructure(
            namespace: namespace, userID: userID, localIdentity: localMemberIdentityStore,
            usesPreviewTrial: usesPreviewTrial)
        let model = IntercomViewModel(
            accountSession: accountSession,
            callAccessNow: callAccessNow,
            callSession: callSession,
            groupRepository: groupRepository,
            appSettingsStore: makeAppSettings(defaults: defaults),
            internetSettingsStore: internetSettingsStore,
            localMemberIdentityStore: localMemberIdentityStore,
            invitationAuthority: DirectInvitationAuthority(keychain: SystemKeychainSecretStore(), namespace: namespace),
            requestMicrophoneAccess: requestSystemMicrophoneAccess,
            callMicrophonePermission: systemCallMicrophonePermission,
            audioSessionManager: processAudioSessionManager
        )
        model.usesPreviewTrial = usesPreviewTrial
        model.prepareProcessServices(callSession: callSession)
        return model
    }

    private func prepareProcessServices(callSession: CallSession?) {
        #if os(iOS) && DEBUG && RIDEINTERCOM_VALIDATION
        (callSession as? InternetCredentialRecoveryFixture)?.bind(self)
        #endif
        #if DEBUG && RIDEINTERCOM_VALIDATION && targetEnvironment(simulator)
        if NotificationResponseFixture.usesLoopbackWorker || TrialTransmissionDeadline.loopbackMemberID != nil {
            setRTCTransportRoutes([.webRTC])
        }
        NotificationResponseFixture.runGroupInvitation(in: self)
        #endif
        monitorGroupDeliveryPath()
    }

    private static func makeAppSettings(defaults: UserDefaults) -> AppSettingsStoring {
        let store = UserDefaultsAppSettingsStore(defaults: defaults)
        #if os(macOS) && DEBUG && !RIDEINTERCOM_VALIDATION
        if MacProductionTrialCall.id != nil { return MacProductionTrialCall.Settings(store) }
        #endif
        return store
    }

    private static func callInfrastructure(
        namespace: String, userID: String, localIdentity: UserDefaultsLocalMemberIdentityStore,
        usesPreviewTrial: Bool
    ) -> (CallSession?, InternetConnectionSettingsStore) {
        if usesPreviewTrial {
            return (nil, InternetConnectionSettingsStore.makeForCurrentProcess(
                namespace: namespace, usesPreviewTrial: true))
        }
        #if DEBUG && RIDEINTERCOM_VALIDATION && targetEnvironment(simulator)
        if let trial = TrialTransmissionDeadline.loopbackInfrastructure(namespace: namespace) { return trial }
        if NotificationResponseFixture.usesLoopbackWorker,
           let store = NotificationResponseFixture.makeStore(
            namespace: namespace, userID: userID, memberID: localIdentity.loadOrCreate().memberID) {
            let memberID = localIdentity.loadOrCreate().memberID
            if let media = NotificationResponseFixture.makeMediaSession(memberID: memberID) {
                return (media, store)
            }
            return (NotificationResponseCallSession(), store)
        }
        #endif
        #if os(iOS) && DEBUG && RIDEINTERCOM_VALIDATION
        if let fixture = InternetCredentialRecoveryFixture.make(namespace: namespace, userID: userID) {
            return (fixture, fixture.settings)
        }
        #endif
        return (nil, InternetConnectionSettingsStore.makeForCurrentProcess(namespace: namespace))
    }

    private func monitorGroupDeliveryPath() {
        guard groupDeliveryClient != nil else { return }
        #if os(iOS)
        #if DEBUG && RIDEINTERCOM_VALIDATION && targetEnvironment(simulator)
        if !NotificationResponseFixture.isGroupInvitationRequested {
            invitationBackgroundTransfer = InvitationBackgroundTransfer.shared
        }
        #else
        invitationBackgroundTransfer = InvitationBackgroundTransfer.shared
        #endif
        #endif
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated {
                self?.groupDeliveryNetworkPathChanged(isAvailable: path.status == .satisfied)
            }
        }
        groupDeliveryPathMonitor = monitor
        monitor.start(queue: .main)
    }

    private static func requestSystemMicrophoneAccess() async -> Bool {
        let granted = await AVAudioApplication.requestRecordPermission()
        if let denied = MicrophonePermissionLog.denied(AVAudioApplication.shared.recordPermission) {
            AppLoggers.app.notice("app.permission.microphone.denied", metadata: denied)
        }
        return granted
    }

    private static func systemCallMicrophonePermission() -> CallMicrophonePermission {
        switch AVAudioApplication.shared.recordPermission {
        case .undetermined: .undetermined
        case .denied: .denied
        case .granted: .granted
        @unknown default: .denied
        }
    }

    static func makeDefaultAudioInputCapture(engine: AVAudioEngine) -> SessionManager.AudioInputStreamCapture {
        SessionManager.AudioInputStreamCapture(
            configuration: .intercom(voiceProcessing: defaultVoiceProcessingConfiguration()), engine: engine
        )
    }

    static func makeDefaultAudioOutputRenderer() -> SessionManager.AudioOutputStreamRenderer {
        SessionManager.AudioOutputStreamRenderer(configuration: .intercom)
    }

    static func defaultVoiceProcessingConfiguration() -> SessionManager.AudioInputVoiceProcessingConfiguration {
        SessionManager.AudioInputVoiceProcessingConfiguration(
            soundIsolationEnabled: false,
            otherAudioDuckingEnabled: defaultDuckOthersEnabled,
            duckingLevel: .minimum,
            inputMuted: false
        )
    }

    static func defaultAudioSessionSnapshot() -> SessionManager.AudioSessionSnapshot {
        SessionManager.AudioSessionSnapshot(
            isActive: false,
            availableInputs: [.systemDefaultInput],
            availableOutputs: [.systemDefaultOutput],
            currentInput: .systemDefaultInput,
            currentOutput: .systemDefaultOutput
        )
    }
}
