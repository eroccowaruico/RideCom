import AVFAudio
import Foundation
import CryptoKit
import AudioCore
import AudioMixer
import Codec
import RTC
import SessionManager
import Testing
import VADGate
import SoundIsolation
import PeakLimiter
@testable import RideIntercom

@MainActor
enum AppTestSupport {
    struct Harness {
        let viewModel: IntercomViewModel
        let callSession: RecordingCallSession
        let groupStore: InMemoryGroupStore
        let audioSessionBackend: FakeAudioSessionBackend
        let inputBackend: FakeInputStreamBackend
        let outputBackend: FakeOutputStreamBackend
        let audioDriver: OfflineAudioDriver
    }

    static func invalidWatchAudioOffer() -> WatchAudioOffer {
        .init(sessionID: UUID(), key: Data(), endpoint: .init(name: "invalid", type: "invalid", domain: "invalid"))
    }

    static func expectFailedWatchAudioAttachment(_ model: IntercomViewModel) async {
        await #expect(throws: (any Error).self) {
            _ = try await model.attachWatchAudio(invalidWatchAudioOffer())
        }
    }

    /// One regular group plus one saved person. The Watch offers individuals only, so its
    /// tests need a saved user as well as a group.
    static func makeHarnessWithSavedUser(
        remote: String = "friend",
        callAccessNow: @escaping @MainActor () -> Date = Date.init
    ) throws -> Harness {
        let group = try IntercomGroup(
            name: "Riders",
            members: [.init(id: "member-local", displayName: "You")],
            accessSecret: "original-key"
        )
        let harness = makeHarness(groups: [group], callAccessNow: callAccessNow)
        let token = try GroupInviteToken.make(
            authority: testInvitationAuthority(),
            signer: testIdentitySigner(remote),
            credential: .init(groupID: group.id, secret: "original-key"),
            groupName: group.name,
            inviterMemberID: remote
        )
        try harness.viewModel.acceptInviteURL(GroupInviteTokenCodec.joinURL(for: token))
        harness.viewModel.disconnect()
        return harness
    }

    static func makeHarness(
        accountSession: AppleAccountSession? = nil,
        callSession suppliedCallSession: (any RideIntercom.CallSession)? = nil,
        audioSessionManager: AudioSessionManager? = nil,
        groups: [IntercomGroup]? = nil,
        groupStore suppliedGroupStore: InMemoryGroupStore? = nil,
        groupRepository suppliedGroupRepository: GroupRepository? = nil,
        credentialStore: GroupCredentialStoring? = nil,
        appSettingsStore: AppSettingsStoring? = nil,
        internetSettingsStore: InternetConnectionSettingsStore? = nil,
        hasInternetCallCredential: Bool = false,
        invitationAuthority: DirectInvitationAuthority? = nil,
        localMemberID: String? = nil,
        enforceCallAccess: Bool? = nil,
        callAccessEvaluation: (@MainActor (Date) -> StoreAccessEvaluation)? = nil,
        callAccessNow: @escaping @MainActor () -> Date = Date.init,
        outputEngine: AVAudioEngine? = nil,
        audioPipeline: AppAudioPipeline? = nil,
        requestMicrophoneAccess: @escaping @MainActor () async -> Bool = { true },
        callMicrophonePermission: @escaping @MainActor () -> CallMicrophonePermission = { .granted }
    ) -> Harness {
        let groups = groups ?? IntercomSeedData.recentGroups
        let credentialStore = credentialStore ?? InMemoryGroupCredentialStore()
        let callSession = RecordingCallSession()
        let groupStore = suppliedGroupStore ?? InMemoryGroupStore(groups: groups)
        if suppliedGroupStore == nil {
            seedGroupCredentials(for: groups, in: groupStore, using: credentialStore)
        }
        let groupRepository = suppliedGroupRepository
            ?? GroupRepository(store: groupStore, credentials: credentialStore)
        let audioSessionBackend = FakeAudioSessionBackend()
        let inputBackend = FakeInputStreamBackend()
        let outputBackend = FakeOutputStreamBackend(renderingEngine: outputEngine)
        let audioDriver = OfflineAudioDriver()
        let memberID = localMemberID ?? groups.first?.members.first?.id ?? "member-local"
        let identityStore = InMemoryLocalMemberIdentityStore(identity: .init(memberID: memberID, displayName: "You"))
        let internetSettingsStore = internetSettingsStore
            ?? fixtureInternetSettingsStore(memberID: memberID, hasInternetCallCredential: hasInternetCallCredential)
        let viewModel = IntercomViewModel(
            accountSession: accountSession ?? signedInAccount(),
            enforceCallAccess: enforceCallAccess,
            callAccessEvaluation: callAccessEvaluation,
            callAccessNow: callAccessNow,
            callSession: suppliedCallSession ?? callSession,
            groupRepository: groupRepository,
            appSettingsStore: appSettingsStore ?? InMemoryAppSettingsStore(),
            internetSettingsStore: internetSettingsStore,
            localMemberIdentityStore: identityStore,
            invitationAuthority: invitationAuthority ?? testInvitationAuthority(),
            requestMicrophoneAccess: requestMicrophoneAccess,
            callMicrophonePermission: callMicrophonePermission,
            audioSessionManager: audioSessionManager ?? AudioSessionManager(backend: audioSessionBackend),
            audioInputCapture: AudioInputStreamCapture(
                configuration: .intercom(voiceProcessing: IntercomViewModel.defaultVoiceProcessingConfiguration()),
                backend: inputBackend
            ),
            audioOutputRenderer: AudioOutputStreamRenderer(configuration: .intercom, backend: outputBackend),
            audioPipeline: audioPipeline ?? AppAudioPipeline(makeEngine: audioDriver.makeEngine),
            callTicker: NoOpCallTicker()
        )
        return Harness(
            viewModel: viewModel,
            callSession: callSession,
            groupStore: groupStore,
            audioSessionBackend: audioSessionBackend,
            inputBackend: inputBackend,
            outputBackend: outputBackend,
            audioDriver: audioDriver
        )
    }

    private static func seedGroupCredentials(
        for groups: [IntercomGroup],
        in groupStore: InMemoryGroupStore,
        using credentialStore: GroupCredentialStoring,
        recordFailure: () -> Void = { Issue.record("Could not seed the test group credential store.") }
    ) {
        for (index, group) in groups.enumerated() {
            guard let secret = group.accessSecret else { continue }
            let reference = UUID()
            do {
                try credentialStore.saveSecret(secret, reference: reference)
            } catch {
                recordFailure()
                continue
            }
            groupStore.snapshot.groups[index].credentialReference = reference
        }
    }

    private static func fixtureInternetSettingsStore(
        memberID: String, hasInternetCallCredential: Bool
    ) -> InternetConnectionSettingsStore {
        let namespace = "RideIntercom.Tests." + UUID().uuidString
        let keychain = DictionaryKeychain()
        let store = InternetConnectionSettingsStore(keychain: keychain, namespace: namespace)
        let key = TestDeviceIdentities.key(memberID).rawRepresentation.base64EncodedString()
        do {
            try keychain.saveSecret(key, service: namespace + ".InternetConnection", account: "identity-key")
            if hasInternetCallCredential {
                try store.save(url: "https://worker.test", token: "fixture-device-token")
            }
        } catch {
            Issue.record("Could not seed the test call credentials.")
        }
        return store
    }

    static func signedInAccount() -> AppleAccountSession {
        let fixture = AccountFixture()
        fixture.signIn()
        fixture.remove()
        return fixture.session
    }

    static func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        // Counted in turns, not on the clock: every test shares the main thread, and time another test
        // spent holding it is not time the awaited work had. Each turn lets the queued main-actor work run.
        let interval = Duration.milliseconds(10)
        var remaining = max(1, Int(timeout / interval))
        while !condition(), remaining > 0 {
            try? await Task.sleep(for: interval)
            remaining -= 1
        }
    }

    static func workspaceRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .resolvingSymlinksInPath()
    }

    static func source(_ relativePath: String) throws -> String {
        let fileURL = workspaceRoot().appendingPathComponent(relativePath)
        return try String(contentsOf: fileURL, encoding: .utf8)
    }

    static func appSwiftSourcePaths() throws -> [String] {
        let appURL = workspaceRoot().appendingPathComponent("RideIntercom")
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(atPath: appURL.path) else { return [] }
        var paths: [String] = []
        while let relative = enumerator.nextObject() as? String {
            if relative == "packages" || relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
                enumerator.skipDescendants()
                continue
            }
            let url = appURL.appendingPathComponent(relative)
            guard url.pathExtension == "swift" else { continue }
            let values = try url.resourceValues(forKeys: resourceKeys)
            guard values.isRegularFile == true else { continue }
            paths.append("RideIntercom/" + relative)
        }
        return paths
    }

    static func receivedAudioPacket(
        peerID: String,
        frame: PCMFrame,
        codec: AudioCodecIdentifier
    ) throws -> RTC.ReceivedAudioPacket {
        RTC.ReceivedAudioPacket(
            peerID: RTC.PeerID(rawValue: peerID),
            packet: try AppAudioCodecBridge.encode(frame, preferred: codec)
        )
    }
}

extension AppTestSupport {
    @Test static func failedGroupCredentialSeedLeavesNoReference() {
        let groups = [IntercomSeedData.recentGroups[0]]
        let store = InMemoryGroupStore(groups: groups)

        var failedWrites = 0
        seedGroupCredentials(for: groups, in: store, using: RejectingGroupCredentialStore()) {
            failedWrites += 1
        }

        #expect(failedWrites == 1)
        #expect(store.snapshot.groups.count == groups.count)
        #expect(store.snapshot.credentialReferences.isEmpty)
    }
}
