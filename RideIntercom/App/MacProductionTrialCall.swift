#if os(macOS) && DEBUG
import AppKit
import CallControl
import Foundation
import RTC

@MainActor
enum MacProductionTrialCall {
    private static let option = "--ridecom-join-production-trial"
    private static let maximumDuration: TimeInterval = 90

    #if !RIDEINTERCOM_VALIDATION
    private static var didAttempt = false
    private static var permitsTrialStart = false

    static var id: UUID? {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, arguments[1] == option else { return nil }
        return UUID(uuidString: arguments[2])
    }

    static func run(in owner: AppCallOwner) {
        guard let id, !didAttempt else { return }
        didAttempt = true
        let clock = ContinuousClock()
        let stopAt = clock.now.advanced(by: .seconds(maximumDuration))
        permitsTrialStart = true
        defer { permitsTrialStart = false }
        guard let model = owner.viewModel,
              model.fixedInternetWorkerOrigin == InternetConnectionSettingsStore.productionOrigin.absoluteString,
              let reference = start(id: id, in: model) else {
            report("refused")
            return
        }
        owner.callPresentationID = UUID()
        report("startedMuted")
        Task { @MainActor [weak model] in
            var result: String?
            do {
                while clock.now < stopAt {
                    guard let model, model.currentCallReference == reference else { return }
                    result = networkResult(in: model, for: reference)
                    if result != nil { break }
                    try await clock.sleep(until: min(stopAt, clock.now.advanced(by: .milliseconds(200))))
                }
                guard model?.currentCallReference == reference else { return }
                report(result ?? "networkResultUnobserved")
                try await clock.sleep(until: stopAt)
            } catch { return }
            guard model?.endCall(reference) == true else { return }
            report("ended")
        }
    }

    static func permitsStart(to destination: CallDestination) -> Bool {
        guard let id else { return true }
        guard permitsTrialStart, destination == .group(id) else { return false }
        permitsTrialStart = false
        return true
    }

    static func requireSingleInstance() {
        guard id != nil, let bundleID = Bundle.main.bundleIdentifier else { return }
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            report("refused")
            exit(2)
        }
    }

    private static func report(_ outcome: String) {
        FileHandle.standardOutput.write(Data("ridecom.productionTrial.\(outcome)\n".utf8))
    }

    /// The fixture must not persist the Internet-only route or recent destination.
    final class Settings: AppSettingsStoring {
        private let source: AppSettingsStoring

        init(_ source: AppSettingsStoring) {
            self.source = source
        }

        func load() -> AppSettings {
            var settings = source.load()
            if settings.enabledRTCTransportRoutes.contains(.webRTC) {
                settings.enabledRTCTransportRoutes = [.webRTC]
            }
            return settings
        }

        func save(_ settings: AppSettings) {}
    }
    #endif

    static func networkResult(in model: IntercomViewModel, for reference: CallReference) -> String? {
        guard reference.groupID != nil, model.currentCallReference == reference else { return nil }
        if model.availableCallRoutes.contains(.webRTC) { return "transportConnected" }
        guard case .retrying(let reason, _) = model.internetTransportFailure else { return nil }
        let sessionCreatePrefix = "Call join · HTTP 502 · create_session · "
        if reason.hasPrefix(sessionCreatePrefix),
           let cause = CloudflareRealtimeSignalingClient.SessionCreateFailureReason(
               rawValue: String(reason.dropFirst(sessionCreatePrefix.count))
           ) {
            return "join502.createSession.\(cause.rawValue)"
        }
        switch reason {
        case "Call join · HTTP 502 · create_session": return "join502.createSession"
        case "Call join · HTTP 502 · persist_member": return "join502.persistMember"
        case "Call join · HTTP 502 · establish_data_channel": return "join502.establishDataChannel"
        case "Call join · HTTP 502 · persist_channels": return "join502.persistChannels"
        case "Call join · HTTP 502": return "join502.stageUnobserved"
        default: return nil
        }
    }

    static func start(id: UUID, in model: IntercomViewModel, now: Date = Date()) -> CallReference? {
        guard model.activeGroupID == nil, model.callMicrophonePermission() == .granted,
              model.hasInternetCredentials, model.enabledRTCTransportRoutes == [.webRTC],
              let group = model.groups.first(where: { $0.id == id }),
              group.kind == .group, group.name == "RideCom Trial " + id.uuidString.prefix(8),
              let expiration = model.groupRepository.issuedOrdinaryGroupInvitations(now: now.timeIntervalSince1970)
                .filter({ $0.groupID == id }).map(\.expiresAt).max()
        else { return nil }

        let idleReference = model.currentCallReference
        guard model.setCallMuted(true, for: idleReference) else { return nil }
        let deadline = min(now.addingTimeInterval(maximumDuration), Date(timeIntervalSince1970: expiration))
        let outcome = model.requestCallStart(to: .group(id), accountAccessID: idleReference.accountAccessID,
            allowSwitchingCall: false, allowsMicrophonePrompt: false, disconnectDeadline: deadline)
        guard case .started(let call) = outcome, call.groupID == id, model.isMuted else { return nil }
        return call
    }
}
#endif
