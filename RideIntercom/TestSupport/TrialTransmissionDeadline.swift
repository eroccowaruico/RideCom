#if os(iOS) && DEBUG && RIDEINTERCOM_VALIDATION
import CallControl
import Foundation
import Synchronization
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
    static let isEnabled = BackgroundCallValidationObservation.isEnabled
        && ProcessInfo.processInfo.environment["RIDEINTERCOM_LOCAL_TESTING"] == "1"
        && requestedGroup != nil

    static func permitsMuteChange(_ muted: Bool, model: IntercomViewModel, reference: CallReference) -> Bool {
        guard isEnabled else { return true }
        if muted {
            window.withLock { $0 = nil }
            pending?.cancel()
            pending = nil
            return true
        }
        guard model.isMuted, let groupID = reference.groupID,
              let group = model.groups.first(where: { $0.id == groupID }), group.kind == .group,
              matchesTrial(group: group) else { return false }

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

    private static func matchesTrial(group: IntercomGroup) -> Bool {
        #if targetEnvironment(simulator)
        if requestedGroup == "1" { return group.name == "Transmit deadline rehearsal" }
        #endif
        return requestedGroup.flatMap(UUID.init(uuidString:)) == group.id
            && group.name == "RideCom Trial " + group.id.uuidString.prefix(8)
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

    #if targetEnvironment(simulator)
    static let usesSyntheticInput = isEnabled && requestedGroup.flatMap(UUID.init(uuidString:)) != nil
        && ProcessInfo.processInfo.environment["RIDEINTERCOM_TRIAL_SYNTHETIC_INPUT"] == "1"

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
