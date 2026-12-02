import AudioMixer

extension AppAudioReceiver {
    static let mixBusID = "rx-master"
    static let outputBusID = "rx-output"
    private static let peerBusPrefix = "rx-peer-"

    static func peerBusID(for peerID: String) -> String { peerBusPrefix + peerID }

    static func peerID(fromBusID busID: String) -> String? {
        guard busID.hasPrefix(peerBusPrefix) else { return nil }
        return String(busID.dropFirst(peerBusPrefix.count))
    }

    static func peerEffectChain(for peerID: String, in snapshot: AudioMixerSnapshot) -> AudioEffectChainSnapshot {
        let id = peerBusID(for: peerID)
        return .init(id: id, effects: snapshot.buses.first { $0.id == id }?.effectChain ?? [])
    }
}
