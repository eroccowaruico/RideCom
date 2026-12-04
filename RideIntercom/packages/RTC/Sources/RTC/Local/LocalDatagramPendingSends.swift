/// Tracks the native sends the transport still owns, independently for each flow.
struct LocalDatagramPendingSends {
    private var bytesByFlow: [ObjectIdentifier: Int] = [:]
    var totalBytes: Int { bytesByFlow.values.reduce(0, +) }

    mutating func reserve(_ size: Int, on flow: ObjectIdentifier, alongside other: ObjectIdentifier?) -> Bool {
        let current = bytesByFlow[flow, default: 0]
        let parallel = other.flatMap { bytesByFlow[$0] } ?? 0
        guard current + parallel + size <= 65_536 else { return false }
        bytesByFlow[flow] = current + size
        return true
    }

    mutating func complete(_ size: Int, on flow: ObjectIdentifier) {
        guard let current = bytesByFlow[flow] else { return }
        bytesByFlow[flow] = max(0, current - size)
    }

    mutating func retire(_ flow: ObjectIdentifier) { bytesByFlow[flow] = nil }
}
