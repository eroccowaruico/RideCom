#if DEBUG && RIDEINTERCOM_VALIDATION && targetEnvironment(simulator)
import Foundation
import RTC

@MainActor
enum NotificationResponseFixture {
    nonisolated static var isRequested: Bool {
        let environment = ProcessInfo.processInfo.environment
        let namespace = Bundle.main.object(forInfoDictionaryKey: "StorageNamespace") as? String
        return namespace?.hasPrefix("RideIntercom.Validation.") == true
            && environment["RIDEINTERCOM_LOCAL_TESTING"] == "1"
            && environment["RIDEINTERCOM_ACCOUNT_FIXTURE"] == "signed-in"
            && environment["RIDEINTERCOM_NOTIFICATION_RESPONSE_FIXTURE"] == "1"
    }

    struct Receiver: Decodable, Sendable {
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
    struct Sender: Decodable, Sendable {
        let memberID: String
        let deviceKey: String
        let userID: String
    }

    nonisolated struct Bootstrap: Decodable, Sendable {
        let receiver: Receiver
        let sender: Sender
        let grant: CallNotificationGrant
        let contactID: UUID
        let port: UInt16
    }

    nonisolated static func bootstrap() throws -> Bootstrap {
        guard isRequested else { throw URLError(.resourceUnavailable) }
        let file = URL.documentsDirectory.appending(path: "notification-worker-fixture.json")
        return try JSONDecoder().decode(Bootstrap.self, from: Data(contentsOf: file))
    }

    static func prepare(defaults: UserDefaults, directory: URL) {
        guard isRequested else { return }
        do {
            let input = try bootstrap()
            defaults.set(input.receiver.memberID, forKey: "RideIntercom.localMemberID")
            let groups = FileGroupStore(directory: directory)
            try groups.lock()
            defer { groups.unlock() }
            if try groups.read() == nil {
                let sender = SavedUser(
                    id: input.contactID, displayName: "Local Notification Sender", memberIDs: [input.sender.memberID],
                    deviceKeys: [input.sender.memberID: input.sender.deviceKey],
                    principal: .init(issuer: "https://127.0.0.1:9", userID: input.sender.userID))
                try groups.commit(.init(users: [sender]))
            }
        } catch {
            preconditionFailure("Could not prepare the local notification contact")
        }
    }

    static func makeStore(namespace: String, userID: String, memberID: String) -> InternetConnectionSettingsStore? {
        guard isRequested, namespace.hasPrefix("RideIntercom.Validation."), userID == AppleAccountFixture.userID,
              let origin = URL(string: "https://127.0.0.1:9") else { return nil }
        let keychain = SystemKeychainSecretStore()
        let store = InternetConnectionSettingsStore(keychain: keychain, namespace: namespace, fixedWorkerOrigin: origin)
        do {
            let input = try bootstrap()
            let receiver = input.receiver
            let service = namespace + ".InternetConnection"
            try keychain.saveSecret(receiver.deviceID, service: service, account: "device-id")
            try keychain.saveSecret(receiver.rawKey, service: service, account: "identity-key")
            let identity = try receiver.identity.verify(origin: origin, trustedIssuerKey: receiver.identity.issuerKey)
            guard identity.memberID == memberID else { throw URLError(.userAuthenticationRequired) }
            try store.save(url: origin.absoluteString, token: receiver.credential.accessToken, identity: identity)
            try store.saveNotificationPermissions([.init(
                contactID: input.contactID,
                owner: .init(issuer: identity.issuer, userID: receiver.credential.userID),
                peer: .init(issuer: identity.issuer, userID: input.sender.userID),
                allowsIncoming: true, receiving: input.grant)])
            return store
        } catch {
            preconditionFailure("Could not prepare the local Worker notification account")
        }
    }

    static func client() -> InternetAccountClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NotificationResponseHTTPBridge.self]
        return InternetAccountClient(session: URLSession(configuration: config))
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
              let input = try? NotificationResponseFixture.bootstrap(),
              var components = URLComponents(url: original, resolvingAgainstBaseURL: false)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(input.port)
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

    func connect(group: IntercomGroup) {}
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
