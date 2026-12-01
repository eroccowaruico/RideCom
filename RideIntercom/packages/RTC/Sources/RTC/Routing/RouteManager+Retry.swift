import Foundation

extension RouteManager {
    func scheduleRetry(for kind: RouteKind, minimumDelay: TimeInterval) {
        guard started.contains(kind), blocked[kind] == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Several state events can report the same outage while a retry is already scheduled.
        if retries[kind]?.deadline.isFinite != true {
            retries[kind] = ConnectionRetry(after: retries[kind], at: now, policy: .connectionRecovery)
        }
        if let deadline = retries[kind]?.deadline, minimumDelay > 0 {
            retries[kind]?.deadline = max(deadline, now + minimumDelay)
        }
    }

    public func retryInternetRouteAfterCredentialChange() async {
        guard request != nil, blocked[.webRTC] == .deviceCredentialRejected,
              let internet = routes[.webRTC] as? any DeviceCredentialRecoveringRoute else { return }
        await internet.requestCredentialRecovery()
    }

    func retryDueRoutes(at now: TimeInterval) async {
        guard let request else { return }
        let token = generation
        for (kind, retry) in retries where now >= retry.deadline && retries[kind]?.deadline == retry.deadline {
            retries[kind]?.beginAttempt()
            started.remove(kind)
            await routes[kind]?.prepare(request)
            guard generation == token else { return }
            await start(kind)
            guard generation == token else { return }
        }
    }
}
