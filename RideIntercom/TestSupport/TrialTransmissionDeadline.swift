#if DEBUG && RIDEINTERCOM_VALIDATION && targetEnvironment(simulator)
import CallControl
import Foundation

@MainActor
enum TrialTransmissionDeadline {
    private static var pending: Task<Void, Never>?

    static func permitsMuteChange(_ muted: Bool, model: IntercomViewModel, reference: CallReference) -> Bool {
        let environment = ProcessInfo.processInfo.environment
        guard BackgroundCallValidationObservation.isEnabled, environment["RIDEINTERCOM_LOCAL_TESTING"] == "1",
              environment["RIDEINTERCOM_TRIAL_TRANSMISSION_DEADLINE"] == "1" else { return true }
        if muted {
            pending?.cancel()
            pending = nil
            return true
        }
        guard model.isMuted, let groupID = reference.groupID,
              model.groups.contains(where: {
                  $0.id == groupID && $0.kind == .group && $0.name == "Transmit deadline rehearsal"
              }) else { return false }

        let clock = ContinuousClock()
        let expires = clock.now.advanced(by: .seconds(5))
        pending?.cancel()
        pending = Task { @MainActor [weak model] in
            do { try await clock.sleep(until: expires) } catch { return }
            guard !Task.isCancelled, let model, model.matchesCurrentCall(reference) else { return }
            model.setCallMuted(true, for: reference)
        }
        return true
    }
}
#endif
