#if os(macOS) && DEBUG && RIDEINTERCOM_VALIDATION
import AppKit
import AudioCore
import AuthenticationServices
import AVFAudio
import CallControl
import Foundation
import RTC
import SessionManager

/// Runs the validation App without an XCTest host or a hardware microphone.
@MainActor
enum MacStandaloneCallTrial {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["AUDIO_E2E_MAC_STANDALONE_TRIAL"] != nil }

    static func makeOwnerIfRequested() -> AppCallOwner? {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["AUDIO_E2E_MAC_STANDALONE_TRIAL"] else { return nil }
        do {
            let fixture = try Fixture(path: path, environment: environment)
            Task {
                do {
                    try await fixture.run()
                    exit(EXIT_SUCCESS)
                } catch {
                    FileHandle.standardError.write(Data("Mac standalone trial failed\n".utf8))
                    exit(EXIT_FAILURE)
                }
            }
            NSApplication.shared.setActivationPolicy(.prohibited)
            return fixture.owner
        } catch {
            FileHandle.standardError.write(Data("Mac standalone trial refused\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private enum Failure: Error { case invalidFixture, timedOut, callChanged }

    private struct Fixture {
        let owner: AppCallOwner
        let model: IntercomViewModel
        let defaults: UserDefaults
        let namespace: String
        let directory: URL
        let group: IntercomGroup
        let peerID: String

        @MainActor
        init(path: String, environment: [String: String]) throws {
            let directory = URL(filePath: path, directoryHint: .isDirectory)
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            guard TrialTransmissionDeadline.isEnabled, environment["AUDIO_E2E_ROLE"] == "a",
                  let rawID = environment["RIDEINTERCOM_TRIAL_TRANSMISSION_DEADLINE"],
                  let groupID = UUID(uuidString: rawID),
                  let port = environment["AUDIO_E2E_MAC_TRIAL_PORT"].flatMap(UInt16.init), port > 0,
                  directory.resolvingSymlinksInPath() == directory.standardizedFileURL,
                  attributes[.type] as? FileAttributeType == .typeDirectory,
                  attributes[.ownerAccountID] as? UInt32 == getuid(), attributes[.posixPermissions] as? Int == 0o700,
                  try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty
            else { throw Failure.invalidFixture }
            let memberID = "e2e-a-" + rawID.prefix(8)
            let peerID = "e2e-b-" + rawID.prefix(8)
            let namespace = "RideIntercom.Validation.MacTrial." + groupID.uuidString
            guard let defaults = UserDefaults(suiteName: namespace),
                  let session = LoopbackWebRTCCallFixture.session(memberID: memberID, port: port, token: rawID),
                  let origin = URL(string: "https://127.0.0.1:\(port)") else { throw Failure.invalidFixture }
            let keychain = MacTrialKeychain()
            let account = AppleAccountSession(keychain: keychain, defaults: defaults, namespace: namespace,
                                              credentialState: { _ in .authorized })
            try Self.signIn(account)
            let identity = UserDefaultsLocalMemberIdentityStore(defaults: defaults, makeID: { memberID })
            identity.saveDisplayName("Mac audio trial")
            let repository = GroupRepository(store: FileGroupStore(directory: directory.appending(path: "Groups")),
                                             credentials: KeychainGroupCredentialStore(keychain: keychain,
                                                                                      namespace: namespace))
            let group = try IntercomGroup(id: groupID, name: "RideCom Trial " + groupID.uuidString.prefix(8),
                                         members: [.init(id: memberID, displayName: "Mac"),
                                                   .init(id: peerID, displayName: "Simulator")])
            _ = try repository.load(localMemberID: identity.loadOrCreate().memberID)
            try repository.save([group], credential: .init(groupID: groupID, secret: "fixture-only-" + rawID))
            let settings = UserDefaultsAppSettingsStore(defaults: defaults)
            settings.save(AppSettings(enabledRTCTransportRoutes: [.webRTC]))
            let internet = InternetConnectionSettingsStore(keychain: keychain, namespace: namespace,
                                                           fixedWorkerOrigin: origin)
            try internet.save(url: origin.absoluteString, token: rawID)
            let model = IntercomViewModel(accountSession: account,
                callAccessEvaluation: { _ in .init(status: .active) },
                callSession: session, groupRepository: repository,
                appSettingsStore: settings, internetSettingsStore: internet, localMemberIdentityStore: identity,
                invitationAuthority: DirectInvitationAuthority(
                    keychain: keychain, namespace: namespace),
                // The injected capture backend has no hardware microphone.
                requestMicrophoneAccess: { true },
                audioInputCapture: AudioInputStreamCapture(
                    configuration: .intercom(voiceProcessing: IntercomViewModel.defaultVoiceProcessingConfiguration()),
                    backend: MacTrialToneInput()))
            self.owner = AppCallOwner(account: account, viewModel: model)
            self.model = model
            (self.defaults, self.namespace, self.directory) = (defaults, namespace, directory)
            (self.group, self.peerID) = (group, peerID)
        }

        @MainActor
        private static func signIn(_ account: AppleAccountSession) throws {
            let request = ASAuthorizationAppleIDProvider().createRequest()
            account.prepare(request)
            guard account.completeSignIn(userID: "mac-standalone-trial", state: request.state, identityToken: nil)
            else { throw Failure.invalidFixture }
        }

        @MainActor
        func run() async throws {
            defer {
                model.disconnect()
                defaults.removePersistentDomain(forName: namespace)
            }
            model.setSoundIsolationEnabled(false)
            model.selectGroup(group)
            let call = model.currentCallReference
            try await waitUntil {
                model.currentCallReference == call && model.availableCallRoutes == [.webRTC]
                    && model.authenticatedPeerIDs == [peerID] && model.isAudioReady && model.isCallMediaStarted
            }
            guard call.groupID == group.id, model.isMuted else { throw Failure.callChanged }
            try Data().write(to: directory.appending(path: "ready"), options: .atomic)
            try await waitUntil { FileManager.default.fileExists(atPath: directory.appending(path: "send").path) }
            guard model.setCallMuted(false, for: call) else { throw Failure.callChanged }
            try String(Date().timeIntervalSince1970).write(to: directory.appending(path: "started-wall"),
                                                          atomically: true, encoding: .utf8)
            try String(ProcessInfo.processInfo.systemUptime).write(to: directory.appending(path: "started"),
                                                                   atomically: true, encoding: .utf8)
            try await Task.sleep(for: .seconds(8))
            guard model.currentCallReference == call, model.authenticatedPeerIDs == [peerID],
                  model.isMuted, model.isAudioReady, model.isCallMediaStarted else { throw Failure.callChanged }
            try Data().write(to: directory.appending(path: "remuted"), options: .atomic)
            try await waitUntil { FileManager.default.fileExists(atPath: directory.appending(path: "finish").path) }
        }

        @MainActor
        private func waitUntil(_ condition: () -> Bool) async throws {
            let stop = ContinuousClock.now + .seconds(35)
            while !condition() {
                guard ContinuousClock.now < stop else { throw Failure.timedOut }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}

private final class MacTrialToneInput: AudioInputStreamBackend {
    private var timer: DispatchSourceTimer?
    func startCapture(configuration: AudioInputStreamConfiguration,
                      onFrame: @escaping (PCMFrame) -> Void) throws -> AudioFormat {
        try stopCapture()
        let format = AudioFormat()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInteractive))
        let samples = (0..<480).map { Float(0.15 * sin(Double($0) * 2 * .pi * 600 / 48_000)) }
        let epoch = ProcessInfo.processInfo.systemUptime
        var sequence: UInt64 = 0
        timer.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10))
        timer.setEventHandler {
            let now = ProcessInfo.processInfo.systemUptime
            sequence = max(sequence + 1, UInt64(max(1, (now - epoch) * 100)))
            onFrame(PCMFrame(sequenceNumber: sequence, format: format,
                             capturedAt: epoch + Double(sequence - 1) * 0.01, samples: samples))
        }
        self.timer = timer
        timer.resume()
        return format
    }

    func stopCapture() throws {
        timer?.cancel()
        timer = nil
    }
}

private final class MacTrialKeychain: KeychainSecretStoring {
    private var values: [String: [String: String]] = [:]
    func accounts(service: String) -> [String] { Array(values[service, default: [:]].keys) }
    func secret(service: String, account: String) -> String? { values[service]?[account] }
    func saveSecret(_ secret: String, service: String, account: String) {
        values[service, default: [:]][account] = secret
    }
    func createSecretIfAbsent(_ secret: String, service: String, account: String) -> String {
        if let existing = values[service]?[account] { return existing }
        saveSecret(secret, service: service, account: account)
        return secret
    }
    func deleteSecret(service: String, account: String) { values[service]?[account] = nil }
}
#endif
