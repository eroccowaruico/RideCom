#if DEBUG && RIDEINTERCOM_VALIDATION && targetEnvironment(simulator)
import CryptoKit
import Foundation
import RTC
@_spi(Validation) import RTCNativeWebRTC

@MainActor
enum NotificationResponseFixture {
    static var deliverRegisteredToken: ((Data) -> Void)?

    static var registrationToken: Data? {
        guard isRequested, let token = try? bootstrap().notificationToken, token.count == 32 else { return nil }
        return token
    }

    nonisolated private static var isLocalValidation: Bool {
        let environment = ProcessInfo.processInfo.environment
        let namespace = Bundle.main.object(forInfoDictionaryKey: "StorageNamespace") as? String
        return namespace?.hasPrefix("RideIntercom.Validation.") == true
            && environment["RIDEINTERCOM_LOCAL_TESTING"] == "1"
            && environment["RIDEINTERCOM_ACCOUNT_FIXTURE"] == "signed-in"
    }

    nonisolated static var isRequested: Bool {
        isLocalValidation && ProcessInfo.processInfo.environment["RIDEINTERCOM_NOTIFICATION_RESPONSE_FIXTURE"] == "1"
    }

    nonisolated static var isGroupInvitationRequested: Bool {
        isLocalValidation && ProcessInfo.processInfo.environment["RIDEINTERCOM_GROUP_INVITATION_FIXTURE"] == "1"
    }

    nonisolated static var usesLoopbackWorker: Bool { isRequested || isGroupInvitationRequested }

    struct WorkerAccount: Decodable, Sendable {
        let credential: Credential
        let identity: DeviceIdentityCertificate
        let memberID: String
        let deviceID: String
        let rawKey: String
    }
    struct Credential: Decodable, Sendable {
        let userID: String
        let accessToken: String
    }
    struct Peer: Decodable, Sendable {
        let memberID: String
        let deviceKey: String
        let userID: String
    }

    private nonisolated struct NotificationBootstrap: Decodable, Sendable {
        let receiver: WorkerAccount
        let sender: Peer
        let grant: CallNotificationGrant
        let contactID: UUID
        let port: UInt16
        let deviceToken: Data
        let callProofChallenge: UUID?
        let media: Media?
    }

    private nonisolated struct Media: Decodable, Sendable {
        let port: UInt16
        let token: UUID
    }

    private nonisolated struct Bootstrap: Decodable, Sendable {
        let local: WorkerAccount
        let peer: Peer
        let contactID: UUID
        let port: UInt16
        var notificationGrant: CallNotificationGrant?
        var notificationToken: Data?
        var callSending: CallNotificationGrant?
        var groupID: UUID?
        var groupSending: CallNotificationGrant?
        var groupReceiving: CallNotificationGrant?
        var callProofChallenge: UUID?
        var media: Media?
    }

    private nonisolated static func bootstrap() throws -> Bootstrap {
        if isGroupInvitationRequested && !isRequested {
            let file = URL.documentsDirectory.appending(path: "group-invitation-worker-fixture.json")
            let input = try JSONDecoder().decode(Bootstrap.self, from: Data(contentsOf: file))
            guard input.groupID != nil, input.notificationGrant == nil,
                  input.notificationToken == nil,
                  (input.groupSending == nil) != (input.groupReceiving == nil) else {
                throw URLError(.userAuthenticationRequired)
            }
            return input
        }
        guard isRequested && !isGroupInvitationRequested else { throw URLError(.resourceUnavailable) }
        let file = URL.documentsDirectory.appending(path: "notification-worker-fixture.json")
        if ProcessInfo.processInfo.environment["RIDEINTERCOM_NOTIFICATION_SEND_FIXTURE"] == "1" {
            let input = try JSONDecoder().decode(Bootstrap.self, from: Data(contentsOf: file))
            guard input.callSending != nil, input.notificationGrant == nil, input.notificationToken == nil,
                  input.groupID == nil, input.groupSending == nil, input.groupReceiving == nil else {
                throw URLError(.userAuthenticationRequired)
            }
            return input
        }
        let input = try JSONDecoder().decode(NotificationBootstrap.self, from: Data(contentsOf: file))
        return Bootstrap(local: input.receiver, peer: input.sender, contactID: input.contactID,
                         port: input.port, notificationGrant: input.grant, notificationToken: input.deviceToken,
                         callProofChallenge: input.callProofChallenge, media: input.media)
    }

    nonisolated static func loopbackPort() throws -> UInt16 {
        let port = try bootstrap().port
        guard port > 0, port != 9 else { throw URLError(.unsupportedURL) }
        return port
    }

    static func recordDirectCall(_ group: IntercomGroup) {
        guard isRequested, group.kind == .direct, let secret = group.accessSecret, !secret.isEmpty,
              let challenge = (try? bootstrap())?.callProofChallenge else { return }
        let key = SymmetricKey(data: Data(secret.utf8))
        let message = Data("notification-direct-call-v1:\(challenge.uuidString):\(group.id.uuidString)".utf8)
        let proof = HMAC<SHA256>.authenticationCode(for: message, using: key)
        let marker = URL.documentsDirectory.appending(path: "notification-direct-call-id")
        try? Data(group.id.uuidString.utf8).write(to: marker, options: .atomic)
        let proofFile = URL.documentsDirectory.appending(path: "notification-direct-call-proof")
        try? Data(proof).write(to: proofFile, options: CallStorageProtection.writingOptions)
    }

    nonisolated static let mediaTone: Double? = {
        guard isRequested, let input = try? bootstrap(), input.media != nil else { return nil }
        return input.callSending == nil ? 1100 : 600
    }()

    static func makeMediaSession(memberID: String) -> RideIntercomCallSessionAdapter? {
        guard isRequested, let input = try? bootstrap(), let media = input.media, media.port > 0,
              input.local.memberID == memberID,
              let url = URL(string: "http://127.0.0.1:\(media.port)") else { return nil }
        let configuration = CloudflareRealtimeConfiguration(workerURL: url, accessToken: media.token.uuidString)
        return RideIntercomCallSessionAdapter(memberID: memberID, internetConfiguration: configuration) { routes, _ in
            RTC.CallSessionFactory.makeSession(.init(
                routeConfiguration: .init(enabledRoutes: routes, preferredRoute: .webRTC),
                webRTC: .init(cloudflareConfigurationProvider: { _ in configuration },
                              engineFactory: { WebRTCNativeEngine(iceServers: [], includeLoopback: true) })))
        }
    }

    static func prepare(defaults: UserDefaults, directory: URL) {
        guard usesLoopbackWorker else { return }
        do {
            let input = try bootstrap()
            defaults.set(input.local.memberID, forKey: "RideIntercom.localMemberID")
            let groups = FileGroupStore(directory: directory)
            try groups.lock()
            defer { groups.unlock() }
            if try groups.read() == nil {
                let peer = SavedUser(
                    id: input.contactID,
                    displayName: input.groupID == nil
                        ? (input.callSending == nil ? "Local Notification Sender" : "Local Notification Recipient")
                        : "Local Group Peer",
                    memberIDs: [input.peer.memberID], deviceKeys: [input.peer.memberID: input.peer.deviceKey],
                    principal: .init(issuer: "https://127.0.0.1:9", userID: input.peer.userID))
                try groups.commit(.init(users: [peer]))
            }
        } catch {
            preconditionFailure("Could not prepare the local Worker contact")
        }
    }

    static func makeStore(namespace: String, userID: String, memberID: String) -> InternetConnectionSettingsStore? {
        guard usesLoopbackWorker, namespace.hasPrefix("RideIntercom.Validation."), userID == AppleAccountFixture.userID,
              let origin = URL(string: "https://127.0.0.1:9") else { return nil }
        let keychain = SystemKeychainSecretStore()
        let store = InternetConnectionSettingsStore(keychain: keychain, namespace: namespace, fixedWorkerOrigin: origin)
        do {
            let input = try bootstrap()
            let local = input.local
            let service = namespace + ".InternetConnection"
            let identity = try local.identity.verify(origin: origin, trustedIssuerKey: local.identity.issuerKey)
            guard identity.memberID == memberID, identity.userID == local.credential.userID,
                  identity.deviceID == local.deviceID else {
                throw URLError(.userAuthenticationRequired)
            }
            try keychain.saveSecret(local.deviceID, service: service, account: "device-id")
            try keychain.saveSecret(local.rawKey, service: service, account: "identity-key")
            try store.save(url: origin.absoluteString, token: local.credential.accessToken, identity: identity)
            try store.saveNotificationPermissions([.init(
                contactID: input.contactID,
                owner: .init(issuer: identity.issuer, userID: local.credential.userID),
                peer: .init(issuer: identity.issuer, userID: input.peer.userID),
                allowsIncoming: input.notificationGrant != nil, receiving: input.notificationGrant,
                sending: input.callSending,
                allowsGroupInvitations: input.groupReceiving == nil ? nil : true,
                groupReceiving: input.groupReceiving, groupSending: input.groupSending)])
            return store
        } catch {
            preconditionFailure("Could not prepare the local Worker account")
        }
    }

    static func client() -> InternetAccountClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NotificationResponseHTTPBridge.self]
        return InternetAccountClient(session: URLSession(configuration: config))
    }

    static func runGroupInvitation(in model: IntercomViewModel) {
        guard isGroupInvitationRequested, let input = try? bootstrap(), let groupID = input.groupID else { return }
        model.groupDeliveryClient = client()
        Task { @MainActor [weak model] in
            guard let model else { return }
            let sends = input.groupSending != nil
            if sends && !model.groups.contains(where: { $0.id == groupID }) {
                let name = "RideCom Trial " + groupID.uuidString.prefix(8)
                guard model.createTalkGroup(name: name, userIDs: [input.contactID], id: groupID) else { return }
            }
            await model.synchronizeGroupDeliveries()
            if sends, model.groupInvitationDeliveries(in: groupID).contains(where: { $0.state == .queued }) {
                FileHandle.standardOutput.write(Data("RIDE_SIMULATOR_GROUP_QUEUED\n".utf8))
            }
        }
    }
}

private nonisolated final class NotificationResponseHTTPBridge: URLProtocol, @unchecked Sendable {
    private static let loopbackSession = URLSession(
        configuration: .ephemeral, delegate: LocalNotificationRedirectPolicy(), delegateQueue: nil)
    private var work: Task<Void, Never>?

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let original = request.url, original.scheme == "https", original.host == "127.0.0.1", original.port == 9,
              original.path.hasPrefix("/api/notifications/"),
              let port = try? NotificationResponseFixture.loopbackPort(),
              var components = URLComponents(url: original, resolvingAgainstBaseURL: false)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(port)
        var forwarded = request
        forwarded.url = components.url
        work = Task { [self, forwarded] in
            do {
                let (data, result) = try await Self.loopbackSession.data(for: forwarded)
                guard let received = result as? HTTPURLResponse,
                      let response = HTTPURLResponse(url: original, statusCode: received.statusCode,
                        httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else {
                    throw URLError(.badServerResponse)
                }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch { client?.urlProtocol(self, didFailWithError: error) }
        }
    }

    override func stopLoading() { work?.cancel() }
}

private nonisolated final class LocalNotificationRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

final class NotificationResponseCallSession: CallSession {
    let activeRouteDebugTypeName = "Local notification validation"
    var onEvent: ((TransportEvent) -> Void)?
    var processReceivedAudio: (@Sendable (RTC.ReceivedAudioPacket) -> AudioPacketReception)?

    func connect(group: IntercomGroup) {
        NotificationResponseFixture.recordDirectCall(group)
    }
    func startMedia() {}
    func stopMedia() {}
    func disconnect() {}
    func setAudioPolicy(_ policy: RTC.RTCAudioPolicy) {}
    func setEnabledRoutes(_ routes: Set<RTC.RouteKind>) {}
    func setLocalMute(_ muted: Bool) {}
    func setOutputMute(_ muted: Bool) {}
    func updateRuntimePackageReports(_ reports: [RTCRuntimePackageReport]) {}
    func sendControl(_ message: ControlMessage) {}
    func sendApplicationData(_ message: ApplicationDataMessage) {}
    func makeAudioPacketSink(whileSourceIsActive: @escaping @Sendable () -> Bool)
        -> @Sendable (RTC.RTCAudioPacket) -> Void { { _ in } }
}
#endif
