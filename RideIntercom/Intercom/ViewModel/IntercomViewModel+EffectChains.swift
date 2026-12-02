import Foundation
import AudioMixer

extension IntercomViewModel {
    var transmitIsolationEffectChainSnapshot: AudioEffectChainSnapshot {
        let id = AppAudioTransmitter.isolationBusID
        return .init(id: id, effects: mixerBusSnapshot(id: id)?.effectChain ?? [])
    }

    var transmitEffectChainSnapshot: AudioEffectChainSnapshot {
        AudioEffectChainSnapshot(
            id: "tx-bus",
            effects: mixerBusSnapshot(id: "tx-bus")?.effectChain ?? []
        )
    }

    func receivePeerEffectChainSnapshot(peerID: String) -> AudioEffectChainSnapshot {
        AppAudioReceiver.peerEffectChain(for: peerID, in: audioMixerSnapshot)
    }

    var receiveMixEffectChainSnapshot: AudioEffectChainSnapshot {
        AudioEffectChainSnapshot(
            id: AppAudioReceiver.mixBusID,
            effects: (mixerBusSnapshot(id: AppAudioReceiver.mixBusID)?.effectChain ?? [])
                + (mixerBusSnapshot(id: AppAudioReceiver.outputBusID)?.effectChain ?? [])
        )
    }
}
