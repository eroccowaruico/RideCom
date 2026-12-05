#if DEBUG && RIDEINTERCOM_VALIDATION
import AudioCore
import CallControl
import Foundation
import RTC
import Synchronization
import Testing
@testable import RideIntercom

extension AppTests {
    @MainActor
    struct ValidationTrialInputTests {
        @Test(arguments: [false, true])
        func trialStopsAtItsDeadlineOrWhenTheCallGenerationChanges(replacesCall: Bool) async throws {
            let settings = InternetConnectionSettingsStore(
                keychain: InternetTestKeychain(), namespace: "trial-input-" + UUID().uuidString,
                permitsServiceAccess: false)
            let harness = AppTestSupport.makeHarness(internetSettingsStore: settings, enforceCallAccess: false)
            let model = harness.viewModel
            defer { model.disconnect() }
            let group = try #require(model.groups.first)
            model.setSoundIsolationEnabled(false)
            model.selectGroup(group)
            await AppTestSupport.waitUntil { model.isAudioReady }
            harness.callSession.authenticate(["member-108"])
            try #require(model.isCallMediaStarted)

            let clock = TrialTestClock()
            let deadline = clock.now() + .seconds(1)
            let reference = model.currentCallReference
            try #require(model.armValidationTrialInput(for: reference, until: deadline, now: clock.now))
            let originalSource = try #require(model.inputFrameDelivery)
            let originalSend = try #require(model.audioPipeline.onTransmitPacket)
            #expect(originalSource.isActive)
            originalSend(.init(sequenceNumber: 900, codec: .pcm16, payload: Data([1, 0])))
            let received = harness.callSession.sentAudioPackets.map(\.sequenceNumber)
            #expect(received == [900])

            if replacesCall {
                model.bindConnectionEvents()
                #expect(model.currentCallReference.groupID == reference.groupID)
                #expect(model.currentCallReference.connectionGeneration != reference.connectionGeneration)
            } else {
                clock.advanceToDeadline()
            }

            #expect(!originalSource.isActive)
            model.bindAudioEvents()
            let newSource = try #require(model.inputFrameDelivery)
            newSource.activate()
            #expect(!newSource.isActive)
            #expect(!model.armValidationTrialInput(
                for: model.currentCallReference, until: clock.now() + .seconds(1), now: clock.now))

            originalSend(.init(sequenceNumber: 901, codec: .pcm16, payload: Data([2, 0])))
            let newSend = try #require(model.audioPipeline.onTransmitPacket)
            newSend(.init(sequenceNumber: 902, codec: .pcm16, payload: Data([3, 0])))
            #expect(harness.callSession.sentAudioPackets.map(\.sequenceNumber) == received)
        }
    }
}

private nonisolated final class TrialTestClock: Sendable {
    private let start = ContinuousClock.now
    private let atDeadline = Atomic(false)

    func now() -> ContinuousClock.Instant {
        atDeadline.load(ordering: .acquiring) ? start + .seconds(1) : start
    }

    func advanceToDeadline() {
        atDeadline.store(true, ordering: .releasing)
    }
}
#endif
