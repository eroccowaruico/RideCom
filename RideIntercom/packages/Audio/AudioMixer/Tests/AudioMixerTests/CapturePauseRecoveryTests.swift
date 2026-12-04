import AudioCore
import AVFAudio
import Foundation
import Testing
@testable import AudioMixer

@Test(arguments: [4, 10])
func quietBurstRecoveryDoesNotCarryIntoTheNextBatch(arrivalGapMilliseconds: Int) {
    let playout = MixerPCMPlayout(mixerFormat: .init(), adaptivePlayout: true)
    func reserve(
        capture: TimeInterval, arrival: TimeInterval, completed: AVAudioFramePosition, audible: Bool = false
    ) -> MixerPCMPlayout.Reservation {
        let reservation = playout.captureTimeReservation(.init(capturedAt: capture, arrivedAt: arrival,
            frameLength: 480, duration: 0.01, audible: audible, position: (completed, completed),
            nativeLead: 0, delay: 0.002, limit: 0.12, packetizationJitter: 0))
        playout.recordScheduled(reservation, frameLength: 480, audible: audible)
        return reservation
    }

    _ = reserve(capture: 0, arrival: 0.020, completed: 1_440, audible: true)
    let firstQuiet = reserve(capture: 0.050, arrival: 0.070, completed: 2_200)
    let nextQuiet = reserve(capture: 0.060, arrival: 0.071, completed: 2_248)
    #expect(firstQuiet.options == .interrupts)
    #expect(nextQuiet.options == .interrupts)

    let arrival = 0.071 + Double(arrivalGapMilliseconds) / 1_000
    let boundary = reserve(capture: 0.070, arrival: arrival, completed: 2_400)
    let sameBatch = arrivalGapMilliseconds == 4
    #expect(boundary.options == (sameBatch ? .interrupts : []))
    #expect(boundary.startSample == (sameBatch ? 2_496 : nextQuiet.startSample + 480))
    let speech = reserve(capture: 0.080, arrival: arrival + 0.010, completed: 2_448, audible: true)
    #expect(speech.startSample == boundary.startSample + 480)
    #expect(speech.options.isEmpty)
    #expect(playout.playbackResetCount == 0)
}

@Test(arguments: [0, 21, 33, 50])
func recoveringExcessWaitInSilencePreservesTheSamplesOnBothSides(transitImprovementMilliseconds: Int) throws {
    let mixer = try AudioMixer(audioFormat: .init())
    let bus = try mixer.createBus("recovering-pause")
    let source = try bus.addPCMSource(id: "voice", maximumBufferedDuration: 0.12,
        captureTimePlayoutDelay: 0.002, adaptivePlayout: true)
    try mixer.routeToOutput(bus)
    try mixer.engine.enableManualRenderingMode(.offline, format: mixer.format, maximumFrameCount: 48)
    try mixer.start(); source.start()
    defer { mixer.stop() }
    let output = try #require(AVAudioPCMBuffer(pcmFormat: mixer.format, frameCapacity: 48))
    let firstPhrasePackets = 25
    let firstReturningPacket = 70
    let packets = pauseRecoveryPackets(firstPhrasePackets: firstPhrasePackets,
        firstReturningPacket: firstReturningPacket, transitImprovementMilliseconds: transitImprovementMilliseconds)
    var next = 0
    var reservations: [MixerPlayoutReservation] = []
    var rendered: [Float] = []
    for millisecond in 0..<1100 {
        let firstPending = next
        while next < packets.count, packets[next].arrival <= millisecond {
            let packet = packets[next]
            try source.schedule(packet.frame, arrivedAt: Double(packet.arrival) / 1000,
                onReservation: { reservations.append($0) })
            next += 1
        }
        if next != firstPending { Thread.sleep(forTimeInterval: 0.002) }
        try #require(mixer.engine.renderOffline(48, to: output) == .success)
        rendered += UnsafeBufferPointer(start: try #require(output.floatChannelData)[0], count: 48)
    }
    let expected = packets.map(\.frame).filter { frame in
        frame.sequenceNumber < firstPhrasePackets || frame.sequenceNumber >= firstReturningPacket
    }.flatMap(\.samples)
    let voiced = rendered.filter { $0 > 0.00001 }
    #expect(voiced.count == expected.count)
    #expect(zip(voiced, expected).allSatisfy { abs($0 - $1) < 0.00001 })
    let returningAmplitude = expected[firstPhrasePackets * 480]
    let returningSpeech = try #require(rendered.firstIndex { $0 >= returningAmplitude - 0.00001 })
    let precedingSpeech = try #require(rendered[..<returningSpeech].lastIndex { $0 > 0.00001 })
    let resumedCaptureTime = Double(firstReturningPacket) / 100
    try verifyRecoveryReservations(reservations, silenceStartsAt: Double(firstPhrasePackets) / 100,
        resumedCaptureTime: resumedCaptureTime, recoveredSamples: transitImprovementMilliseconds * 48)

    let firstSpeech = try #require(rendered.firstIndex { $0 > 0.00001 })
    let firstArrival = try #require(packets.first).arrival
    let returningArrival = try #require(packets.first { $0.frame.capturedAt == resumedCaptureTime }).arrival
    // Both phrases use the same arrival-to-output allowance once the early
    // excess is removed. Check native output and not just the reservation.
    let firstWait = firstSpeech - firstArrival * 48
    let returningWait = returningSpeech - returningArrival * 48
    #expect(abs(returningWait - firstWait) <= 1)
    let pauseSamples = (450 - transitImprovementMilliseconds) * 48
    #expect(abs(returningSpeech - precedingSpeech - 1 - pauseSamples) <= 1)
    #expect((source.playoutAdjustmentCount > 0) == (transitImprovementMilliseconds > 0))
    #expect(source.playbackResetCount == 0)
}

private func pauseRecoveryPackets(
    firstPhrasePackets: Int, firstReturningPacket: Int, transitImprovementMilliseconds: Int
) -> [(arrival: Int, frame: PCMFrame)] {
    (Array(0..<49) + Array(firstReturningPacket..<95)).map { packet in
        let isVoiced = packet < firstPhrasePackets || packet >= firstReturningPacket
        let samples = (0..<480).map { sample in
            isVoiced ? 0.1 + Float(packet * 480 + sample) * 0.00001 : 0
        }
        let arrival = packet * 10 + 13
        // Transit improves during silence. Packets already in flight are
        // delivered in order as one burst when they catch up to packet 30.
        let oldTransit = transitImprovementMilliseconds
        let arrivalMilliseconds = packet < 31 ? arrival + oldTransit : max(313 + oldTransit, arrival)
        let frame = PCMFrame(sequenceNumber: UInt64(packet), capturedAt: Double(packet) / 100, samples: samples)
        return (arrival: arrivalMilliseconds, frame: frame)
    }
}

private func verifyRecoveryReservations(
    _ reservations: [MixerPlayoutReservation], silenceStartsAt: TimeInterval,
    resumedCaptureTime: TimeInterval, recoveredSamples: Int
) throws {
    let initial = try #require(reservations.first)
    let resumed = try #require(reservations.first { $0.capturedAt == resumedCaptureTime })
    let latestAnchor = try #require(reservations.last { $0.anchorLead != nil })
    let initialTheoreticalStart = initial.startSample + Int64((resumedCaptureTime * 48_000).rounded())
    #expect(abs(resumed.startSample - initialTheoreticalStart + Int64(recoveredSamples)) <= 1)
    if recoveredSamples == 0 {
        #expect(latestAnchor.capturedAt == initial.capturedAt)
    } else {
        #expect(latestAnchor.capturedAt >= silenceStartsAt)
        #expect(latestAnchor.capturedAt < resumed.capturedAt)
    }
}
