#if os(iOS)
import AppIntents
import CallControl
import CryptoKit
import Foundation
import RTC
import UniformTypeIdentifiers

nonisolated enum TestCallAction: String, AppEnum {
    case production, preview, checkService, readRoutes, internetOnly, nearbyOnly, allRoutes
    case prepareGroup, syncInvitations, startMuted, status, mute, unmute, end, removeGroup

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "RideCom test action"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .production: "Use production", .preview: "Use preview", .checkService: "Check Internet service",
        .readRoutes: "Read communication routes", .internetOnly: "Use Internet only",
        .nearbyOnly: "Use nearby only", .allRoutes: "Use both routes",
        .prepareGroup: "Prepare a test group", .syncInvitations: "Sync invitations",
        .startMuted: "Start a muted test call", .status: "Read test call status",
        .mute: "Mute test call", .unmute: "Unmute test call", .end: "End test call",
        .removeGroup: "Remove test group"
    ]
}

struct RunRideComTestActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Run RideCom test action"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Action") var action: TestCallAction
    @Parameter(title: "Test group ID") var groupID: String?
    @Parameter(title: "Saved partner ID") var partnerID: String?
    @Parameter(title: "Test call duration in seconds") var duration: Int?
    @AppDependency var owner: AppCallOwner

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$action)") {
            \.$groupID
            \.$partnerID
            \.$duration
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let result = try await owner.runTestCallAction(
            action, groupID: groupID, partnerID: partnerID, duration: duration)
        return .result(value: result)
    }
}

nonisolated enum TestCallBackgroundAction: String, AppEnum {
    case readRoutes, startMuted, status, progress, mute, end

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "RideCom background test action"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .readRoutes: "Read communication routes", .startMuted: "Start a muted test call",
        .status: "Read test call status", .progress: "Read test call progress",
        .mute: "Mute test call", .end: "End test call"
    ]

}

struct RunRideComBackgroundTestActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Run RideCom background test action"
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Action") var action: TestCallBackgroundAction
    @Parameter(title: "Test group ID") var groupID: String?
    @AppDependency var owner: AppCallOwner

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$action) in the background") {
            \.$groupID
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let result = try await owner.runBackgroundTestCallAction(action, groupID: groupID)
        return .result(value: result)
    }
}

struct AuthorizeRideComBackgroundCallIntent: AppIntent {
    static let title: LocalizedStringResource = "Authorize one RideCom background test call"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Test group ID") var groupID: String
    @Parameter(title: "Test call duration in seconds") var duration: Int?
    @AppDependency var owner: AppCallOwner

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try await owner.authorizeBackgroundTestCallStart(groupID: groupID, duration: duration ?? 120)
        return .result(value: "start-authorized")
    }
}

struct BackgroundTestCallStart {
    let groupID: UUID
    let idleReference: CallReference
    let environment: InternetTrialEnvironment
    let credentialDigest: Data
    let routes: Set<RTC.RouteKind>
    let duration: Int
    let expires: ContinuousClock.Instant
}

struct MakeRideComTestInvitationIntent: AppIntent {
    static let title: LocalizedStringResource = "Make RideCom test invitation"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Test group ID") var groupID: String
    @AppDependency var owner: AppCallOwner

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let model = try await owner.verifiedTrialModel()
        let id = try TestCallGroup.identifier(groupID)
        guard TestCallGroup.exists(id, in: model), model.localAccountPrincipal != nil,
              let url = model.makeGroupInviteURL(for: id) else {
            throw TestCallGroup.unavailable
        }
        let file = IntentFile(
            data: Data(url.absoluteString.utf8), filename: "RideCom-test-invitation.txt", type: .plainText)
        return .result(value: file)
    }
}

struct OpenRideComTestInvitationIntent: AppIntent {
    static let title: LocalizedStringResource = "Open RideCom test invitation"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Test invitation file") var invitation: IntentFile
    @AppDependency var owner: AppCallOwner

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await owner.openTestInvitation(invitation.data))
    }
}

@MainActor private enum TestCallGroup {
    static var unavailable: CallIntentError {
        .unavailable("The RideCom test action could not be completed.")
    }

    static func identifier(_ value: String?) throws -> UUID {
        guard let value, let id = UUID(uuidString: value) else { throw unavailable }
        return id
    }

    static func name(_ id: UUID) -> String { "RideCom Trial " + id.uuidString.prefix(8) }

    static func exists(_ id: UUID, in model: IntercomViewModel) -> Bool {
        model.groups.contains { $0.id == id && $0.kind == .group && $0.name == name(id) }
    }

    static func credentialDigest(_ id: UUID, in model: IntercomViewModel) -> Data? {
        guard let secret = try? model.groupRepository.credential(for: id)?.secret else { return nil }
        return credentialDigest(secret)
    }

    static func credentialDigest(_ secret: String) -> Data {
        Data(SHA256.hash(data: Data(secret.utf8)))
    }
}

extension AppCallOwner {
    func openTestInvitation(_ data: Data, authorize: () -> Bool = { true }) async throws -> String {
        let model = try await verifiedTrialModel()
        guard authorize(), data.count <= 8192,
              let value = String(data: data, encoding: .utf8), let url = URL(string: value),
              let token = try? GroupInviteTokenCodec.decodeJoinURL(url),
              token.groupName == TestCallGroup.name(token.groupID),
              let local = model.localAccountPrincipal, let trust = try? model.internetSettingsStore.identityTrust(),
              let proof = token.identityProof,
              let sender = try? proof.certificate?.verify(origin: trust.origin, trustedIssuerKey: trust.issuerKey),
              sender.userID != local.userID, sender.memberID == token.inviterMemberID,
              sender.deviceKey == proof.publicKey,
              !model.groups.contains(where: { $0.id == token.groupID })
                  || TestCallGroup.exists(token.groupID, in: model) else {
            throw TestCallGroup.unavailable
        }
        let wasAlreadySaved = TestCallGroup.exists(token.groupID, in: model)
        do { try model.acceptInviteURL(url, connectIfIdle: false) } catch { throw TestCallGroup.unavailable }
        guard TestCallGroup.exists(token.groupID, in: model) else { return "waiting" }
        if !wasAlreadySaved {
            let digest = TestCallGroup.credentialDigest(token.groupSecret)
            if TestCallGroup.credentialDigest(token.groupID, in: model) == digest {
                preparedTestGroupCredentials[token.groupID] = digest
            }
        }
        return "saved"
    }

    func runBackgroundTestCallAction(_ action: TestCallBackgroundAction, groupID: String?) async throws -> String {
        let model = try await verifiedTrialModel()
        if action == .readRoutes { return try await runTestConnectionAction(.readRoutes, model: model) }
        let id = try TestCallGroup.identifier(groupID)
        if action == .startMuted {
            try startAuthorizedBackgroundTestCall(id, in: model)
            return "started-muted"
        }
        guard let reference = backgroundTestCallReference, reference.groupID == id,
              model.matchesCurrentCall(reference), TestCallGroup.exists(id, in: model) else {
            throw TestCallGroup.unavailable
        }
        switch action {
        case .progress: return model.trialCallProgress
        case .status: return testGroupStatus(id, in: model)
        case .mute: return try runActiveTestCallAction(.mute, groupID: id, model: model)
        case .end: return try runActiveTestCallAction(.end, groupID: id, model: model)
        case .readRoutes, .startMuted: throw TestCallGroup.unavailable
        }
    }

    fileprivate func authorizeBackgroundTestCallStart(groupID: String, duration: Int) async throws {
        let model = try await verifiedTrialModel()
        let id = try TestCallGroup.identifier(groupID)
        guard (1...600).contains(duration), model.canStartBackgroundTrial,
              TestCallGroup.exists(id, in: model), let digest = preparedTestGroupCredentials[id],
              TestCallGroup.credentialDigest(id, in: model) == digest else {
            throw TestCallGroup.unavailable
        }
        backgroundTestCallStart = .init(
            groupID: id, idleReference: model.currentCallReference, environment: internetTrialEnvironment,
            credentialDigest: digest, routes: model.enabledRTCTransportRoutes,
            duration: duration, expires: .now.advanced(by: .seconds(120)))
    }

    private func startAuthorizedBackgroundTestCall(_ id: UUID, in model: IntercomViewModel) throws {
        guard let permit = backgroundTestCallStart, permit.groupID == id else { throw TestCallGroup.unavailable }
        backgroundTestCallStart = nil
        guard permit.expires > .now, model.matchesCurrentCall(permit.idleReference),
              permit.environment == internetTrialEnvironment, model.canStartBackgroundTrial,
              permit.routes == model.enabledRTCTransportRoutes,
              TestCallGroup.exists(id, in: model), preparedTestGroupCredentials[id] == permit.credentialDigest,
              TestCallGroup.credentialDigest(id, in: model) == permit.credentialDigest else {
            throw TestCallGroup.unavailable
        }
        let reference = model.requestBackgroundTrialStart(
            groupID: id, accountAccessID: permit.idleReference.accountAccessID,
            disconnectDeadline: model.callAccessNow().addingTimeInterval(TimeInterval(permit.duration))
        )
        guard let reference else { throw TestCallGroup.unavailable }
        backgroundTestCallReference = reference
    }

    func runTestCallAction(
        _ action: TestCallAction, groupID: String?, partnerID: String?, duration: Int? = nil,
        authorize: () -> Bool = { true }
    ) async throws -> String {
        let model = try await verifiedTrialModel()
        guard authorize() else { throw TestCallGroup.unavailable }
        switch action {
        case .production, .preview, .checkService, .readRoutes, .internetOnly, .nearbyOnly, .allRoutes:
            return try await runTestConnectionAction(action, model: model)
        case .syncInvitations:
            await model.synchronizeGroupDeliveries()
            guard viewModel === model else { throw TestCallGroup.unavailable }
            return "sync-finished"
        default:
            let id = try TestCallGroup.identifier(groupID)
            return try runTestGroupAction(
                action, groupID: id, partnerID: partnerID, duration: duration ?? 120, model: model)
        }
    }

    private func runTestConnectionAction(_ action: TestCallAction, model: IntercomViewModel) async throws -> String {
        switch action {
        case .production, .preview:
            guard changeTestConnection(action == .production ? .production : .preview) else {
                throw TestCallGroup.unavailable
            }
        case .checkService:
            let prior = model.internetServiceCheckResult?.id
            await model.checkInternetService()
            guard viewModel === model, let result = model.internetServiceCheckResult, result.id != prior else {
                throw TestCallGroup.unavailable
            }
            return result.outcome.rawValue
        case .readRoutes:
            return switch model.enabledRTCTransportRoutes {
            case [.webRTC]: "internetOnly"
            case [.multipeer]: "nearbyOnly"
            default: "allRoutes"
            }
        default:
            try setTestRoutes(action, in: model)
        }
        return action.rawValue
    }

    private func setTestRoutes(_ action: TestCallAction, in model: IntercomViewModel) throws {
        guard !model.hasAnyActiveGroupConnection, model.accountCallWaitingForEnrollment == nil,
              model.callMicrophonePermissionRequest == nil, model.contactInvitationSession == nil else {
            throw TestCallGroup.unavailable
        }
        let routes: Set<RTC.RouteKind> = switch action {
        case .internetOnly: [.webRTC]
        case .nearbyOnly: [.multipeer]
        default: [.webRTC, .multipeer]
        }
        model.setRTCTransportRoutes(routes)
    }

    private func runTestGroupAction(
        _ action: TestCallAction, groupID: UUID, partnerID: String?, duration: Int, model: IntercomViewModel
    ) throws -> String {
        if action == .prepareGroup {
            let partners = try partnerID.map { [try TestCallGroup.identifier($0)] } ?? []
            let wasAlreadySaved = TestCallGroup.exists(groupID, in: model)
            guard !model.hasAnyActiveGroupConnection,
                  model.createTalkGroup(name: TestCallGroup.name(groupID), userIDs: Set(partners),
                                        id: groupID, connectIfIdle: false) else {
                throw TestCallGroup.unavailable
            }
            if !wasAlreadySaved {
                preparedTestGroupCredentials[groupID] = TestCallGroup.credentialDigest(groupID, in: model)
            }
            return "prepared"
        }
        guard TestCallGroup.exists(groupID, in: model) else { throw TestCallGroup.unavailable }
        switch action {
        case .startMuted:
            try startMutedTestGroup(groupID, duration: duration, in: model)
            return "started-muted"
        case .status:
            return testGroupStatus(groupID, in: model)
        case .removeGroup:
            guard model.activeGroupID != groupID, model.deleteGroup(groupID) else { throw TestCallGroup.unavailable }
            preparedTestGroupCredentials.removeValue(forKey: groupID)
            return "removed"
        default:
            return try runActiveTestCallAction(action, groupID: groupID, model: model)
        }
    }

    private func startMutedTestGroup(_ groupID: UUID, duration: Int, in model: IntercomViewModel) throws {
        guard (1...600).contains(duration), !model.hasAnyActiveGroupConnection,
              model.accountCallWaitingForEnrollment == nil, model.callMicrophonePermission() == .granted,
              model.setCallMuted(true, for: model.currentCallReference) else { throw TestCallGroup.unavailable }
        let allowsBackgroundControl = preparedTestGroupCredentials[groupID].map {
            TestCallGroup.credentialDigest(groupID, in: model) == $0
        } ?? false
        let start = model.requestCallStart(
            to: .group(groupID), accountAccessID: model.accountAccessID,
            allowSwitchingCall: false, allowsMicrophonePrompt: false,
            disconnectDeadline: Date().addingTimeInterval(TimeInterval(duration))
        )
        guard case .started(let reference) = start else { throw TestCallGroup.unavailable }
        backgroundTestCallReference = allowsBackgroundControl ? reference : nil
    }

    private func testGroupStatus(_ groupID: UUID, in model: IntercomViewModel) -> String {
        guard model.activeGroupID == groupID else { return "idle" }
        if model.availableCallRoutes.contains(.webRTC) { return "internet-connected" }
        if model.availableCallRoutes.contains(.multipeer) { return "nearby-connected" }
        return "waiting"
    }

    private func runActiveTestCallAction(
        _ action: TestCallAction, groupID: UUID, model: IntercomViewModel
    ) throws -> String {
        guard model.activeGroupID == groupID else { throw TestCallGroup.unavailable }
        let reference = model.currentCallReference
        switch action {
        case .end:
            guard model.endCall(reference) else { throw TestCallGroup.unavailable }
            return "ended"
        case .mute, .unmute:
            guard model.setCallMuted(action == .mute, for: reference) else { throw TestCallGroup.unavailable }
            return action == .mute ? "muted" : "unmuted"
        default:
            throw TestCallGroup.unavailable
        }
    }
}
#endif
