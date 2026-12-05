#if DEBUG && RIDEINTERCOM_VALIDATION && (os(iOS) || os(macOS))
import CallControl
import Foundation
import Synchronization
#if os(macOS)
import RTC
#endif
#if targetEnvironment(simulator)
import AudioCore
#endif

@MainActor
enum TrialTransmissionDeadline {
    private struct Window: Sendable {
        let reference: CallReference
        let expires: ContinuousClock.Instant
    }

    private nonisolated static let window = Mutex<Window?>(nil)
    private static var pending: Task<Void, Never>?
    private static let requestedGroup = ProcessInfo.processInfo.environment["RIDEINTERCOM_TRIAL_TRANSMISSION_DEADLINE"]
    private static let requestedGroupID = requestedGroup.flatMap(UUID.init(uuidString:))
    #if os(macOS)
    private static let macFixtureRole = ProcessInfo.processInfo.environment["AUDIO_E2E_ROLE"]
    private static let isValidationHost =
        Bundle.main.object(forInfoDictionaryKey: "StorageNamespace") as? String == "RideIntercom.Validation.Xcode"
        && ProcessInfo.processInfo.environment["AUDIO_E2E_TIMED_TRIAL"] == "1"
        && (macFixtureRole == "a" || macFixtureRole == "b")
        && requestedGroupID != nil
    #else
    private static let isValidationHost = BackgroundCallValidationObservation.isEnabled
    #endif
    static let isEnabled = isValidationHost
        && ProcessInfo.processInfo.environment["RIDEINTERCOM_LOCAL_TESTING"] == "1"
        && requestedGroup != nil
    #if os(iOS)
    private static let installedSendingRequested =
        ProcessInfo.processInfo.environment["RIDEINTERCOM_TRIAL_INSTALLED_SENDER"] == "1"
    #endif

    static func permitsMuteChange(_ muted: Bool, model: IntercomViewModel, reference: CallReference) -> Bool {
        guard isEnabled else { return true }
        if muted {
            window.withLock { $0 = nil }
            pending?.cancel()
            pending = nil
            return true
        }
        guard model.isMuted, matchingGroupID(model: model, reference: reference) != nil else { return false }
        #if os(macOS)
        guard let requestedGroup, let origin = model.fixedInternetWorkerOrigin.flatMap(URL.init(string:)),
              origin.scheme == "https", origin.host == "127.0.0.1", origin.port != nil,
              model.availableCallRoutes == [.webRTC], model.isCallMediaStarted, model.isAudioReady
        else { return false }
        let otherRole = macFixtureRole == "a" ? "b" : "a"
        guard model.authenticatedPeerIDs == ["e2e-\(otherRole)-\(requestedGroup.prefix(8))"] else { return false }
        #else
        if installedSendingRequested, !installedSenderIsReady(model: model, reference: reference) {
            return false
        }
        #endif

        let clock = ContinuousClock()
        let expires = clock.now.advanced(by: .seconds(5))
        window.withLock { $0 = Window(reference: reference, expires: expires) }
        #if targetEnvironment(simulator)
        if usesSyntheticInput {
            let marker = FileManager.default.temporaryDirectory.appendingPathComponent("trial-transmission-start.txt")
            try? String(Date().timeIntervalSince1970).write(to: marker, atomically: true, encoding: .utf8)
        }
        #endif
        pending?.cancel()
        pending = Task { @MainActor [weak model] in
            do { try await clock.sleep(until: expires) } catch { return }
            guard !Task.isCancelled, let model, model.matchesCurrentCall(reference) else { return }
            model.setCallMuted(true, for: reference)
        }
        return true
    }

    private static func matchingGroupID(model: IntercomViewModel, reference: CallReference) -> UUID? {
        guard let groupID = reference.groupID,
              let group = model.groups.first(where: { $0.id == groupID }), group.kind == .group else { return nil }
        #if targetEnvironment(simulator)
        if requestedGroup == "1", group.name == "Transmit deadline rehearsal" { return groupID }
        #endif
        guard requestedGroupID == groupID, group.name == "RideCom Trial " + groupID.uuidString.prefix(8)
        else { return nil }
        return groupID
    }

    static func audioPermission(for reference: CallReference) -> (@Sendable () -> Bool)? {
        guard isEnabled else { return nil }
        return {
            window.withLock { current in
                guard let current, current.reference == reference else { return false }
                return ContinuousClock.now < current.expires
            }
        }
    }

    #if os(iOS)
    private static func installedSenderIsReady(model: IntercomViewModel, reference: CallReference) -> Bool {
        requestedGroupID != nil && requestedGroupID == reference.groupID && model.matchesCurrentCall(reference)
            && model.isCallMediaStarted && model.isAudioReady && model.authenticatedPeerIDs.count == 1
    }

    static func installedTrialGroupID(model: IntercomViewModel, reference: CallReference) -> UUID? {
        guard isEnabled, installedSendingRequested, installedSenderIsReady(model: model, reference: reference)
        else { return nil }
        return matchingGroupID(model: model, reference: reference)
    }
    #endif

    #if targetEnvironment(simulator)
    static let usesSyntheticInput = isEnabled && requestedGroupID != nil
        && ProcessInfo.processInfo.environment["RIDEINTERCOM_TRIAL_SYNTHETIC_INPUT"] == "1"

    private static let loopbackPort: UInt16? = {
        guard usesSyntheticInput,
              let value = ProcessInfo.processInfo.environment["RIDEINTERCOM_TRIAL_WEBRTC_PORT"],
              let port = UInt16(value), port > 0 else { return nil }
        return port
    }()

    static var loopbackMemberID: String? {
        guard loopbackPort != nil, let requestedGroup else { return nil }
        return "e2e-a-" + requestedGroup.prefix(8)
    }

    static func prepareLoopbackIdentity(defaults: UserDefaults) {
        if let memberID = loopbackMemberID { defaults.set(memberID, forKey: "RideIntercom.localMemberID") }
    }

    static func loopbackInfrastructure(namespace: String) -> (CallSession, InternetConnectionSettingsStore)? {
        guard namespace.hasPrefix("RideIntercom.Validation."), let memberID = loopbackMemberID,
              let port = loopbackPort, let requestedGroup,
              let origin = URL(string: "https://127.0.0.1:\(port)"),
              let session = LoopbackWebRTCCallFixture.session(memberID: memberID, port: port, token: requestedGroup)
        else { return nil }
        let store = InternetConnectionSettingsStore(keychain: SystemKeychainSecretStore(), namespace: namespace,
                                                    fixedWorkerOrigin: origin)
        do {
            try store.save(url: origin.absoluteString, token: requestedGroup)
            return (session, store)
        } catch {
            preconditionFailure("Could not prepare the validation WebRTC account")
        }
    }

    nonisolated static func syntheticInput(replacing frame: PCMFrame, frequency: Double) -> PCMFrame {
        var signal = frame
        let phase = frame.capturedAt.truncatingRemainder(dividingBy: 1)
        let channels = frame.format.channelCount
        let rate = frame.format.sampleRate
        signal.samples = frame.samples.indices.map { index in
            Float(0.15 * sin(2 * .pi * frequency * (phase + Double(index / channels) / rate)))
        }
        return signal
    }
    #endif
}
#endif
