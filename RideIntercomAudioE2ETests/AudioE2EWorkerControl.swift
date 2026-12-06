import Foundation
import Network
import RTC
@_spi(Validation) import RTCNativeWebRTC
import XCTest

struct AudioE2EWorkerConnection {
    let url: URL?
    let fixture: AudioE2EWorker?
    let room: String

    func settingsOrigin() throws -> URL {
        var origin = try XCTUnwrap(url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(origin.host, "127.0.0.1")
        origin.scheme = "https"
        return try XCTUnwrap(origin.url)
    }
}

extension AudioE2ETests {
    @MainActor
    func startWorker(for options: AudioE2ENetworkRun) async throws -> AudioE2EWorkerConnection {
        let room = RTCCredential.derived(groupID: options.groupID.uuidString, secret: options.groupSecret).groupHash
        guard options.usesInternet || options.waitsForLateParticipant || options.dualRouteRole != nil else {
            return AudioE2EWorkerConnection(url: nil, fixture: nil, room: room)
        }
        let url = try XCTUnwrap(URL(string: try XCTUnwrap(options.workerURL)))
        guard options.role == "a" || options.observesStandaloneTrialSender else {
            return AudioE2EWorkerConnection(url: url, fixture: nil, room: room)
        }
        let fixture = try AudioE2EWorker(
            port: UInt16(try XCTUnwrap(url.port)), run: options.identifier, room: room,
            checksInternetRecovery: options.checksInternetRecovery,
            holdsInternetSignaling: options.startsBeforeInternet, leavesICEUnanswered: options.waitsForInternet,
            credentialRejectionStage: options.credentialRejectionStage,
            rejectsInitialJoin: options.checksInitialJoinRecovery, limitsInitialICE: options.checksInitialICERecovery
        )
        try await fixture.start()
        addTeardownBlock { await fixture.stop() }
        return AudioE2EWorkerConnection(url: url, fixture: fixture, room: room)
    }
}

extension AudioE2EWorker {
    static func waitForPairStage(
        at worker: URL, room: String, run: AudioE2ENetworkRun, phase: String, timeout: Double
    ) async throws {
        let url = worker.appendingPathComponent("api/rooms/\(room)/test-pair-stage")
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.httpMethod = "POST"
        request.setValue("Bearer " + run.identifier, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["participantId": run.memberID, "stage": phase])
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        print("Audio E2E: Synchronizing \(phase) through the fixture worker")
        repeat {
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               try JSONDecoder().decode([String: Bool].self, from: data)["ready"] == true { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw NSError(domain: "AudioE2E.PairStage.\(phase)", code: 1)
    }

    static func waitForFirstParticipant(at worker: URL, room: String, token: String, timeout: Int) async throws {
        let url = worker.appendingPathComponent("api/rooms/\(room)/test-waiting-participant")
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while ContinuousClock.now < deadline {
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let state = try? JSONDecoder().decode([String: Bool].self, from: data), state["ready"] == true {
                return
            }
            try await Task.sleep(for: timeout > 45 ? .seconds(1) : .milliseconds(150))
        }
        throw NSError(domain: "AudioE2E.WaitingParticipant", code: 1)
    }

    static func signalInternetOutage(_ phase: String, at workerURL: URL, room: String,
                                     token: String, participantID: String) async throws {
        let url = workerURL.appendingPathComponent("api/rooms/\(room)/test-internet-outage-\(phase)")
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["participantId": participantID])
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = try XCTUnwrap((response as? HTTPURLResponse)?.statusCode)
        guard status == 200 else { throw NSError(domain: "AudioE2E.InternetOutage.\(phase)", code: status) }
    }
}

struct AudioE2EPairStages {
    private var arrivals: [String: Set<String>] = [:]
    private var peerCleanupResponseSent = false

    mutating func ready(
        _ request: AudioE2EWorkerHTTP.Request, peers: Set<String>, cleanupComplete: Bool, run: String
    ) throws -> Bool {
        guard request.method == "POST", let id = request.body["participantId"] as? String,
              peers.contains(id), let stage = request.body["stage"] as? String, (1...80).contains(stage.count)
        else { throw URLError(.badServerResponse) }
        arrivals[stage, default: []].insert(id)
        guard arrivals[stage] == peers else { return false }
        guard stage == "initial-recovery-cleanup" || stage == "rapid-final-cleanup" else { return true }
        return cleanupComplete && (id == "e2e-b-\(run.prefix(8))" || peerCleanupResponseSent)
    }

    mutating func noteResponse(_ request: AudioE2EWorkerHTTP.Request, ready: Bool, run: String) {
        // The host tears down the shared fixture after its test returns.
        if ready, let stage = request.body["stage"] as? String,
           stage == "initial-recovery-cleanup" || stage == "rapid-final-cleanup",
           request.body["participantId"] as? String == "e2e-b-\(run.prefix(8))" {
            peerCleanupResponseSent = true
        }
    }
}

struct AudioE2EInitialICELimit {
    private static let retryAfter = 3
    private var rejectedAt: ContinuousClock.Instant?
    private var retry: Duration?
    private let startedAt = ContinuousClock.now
    var passed: Bool { retry.map { $0 >= .seconds(Self.retryAfter) } == true }

    func observe(
        _ request: AudioE2EWorkerHTTP.Request, operation: String, path: [String], run: String, joined: Int
    ) -> String {
        guard operation == "ice", path.count == 2 else { return operation }
        let role = path[1] == "e2e-a-\(run.prefix(8))" ? "a" : "b"
        let phase = request.method == "DELETE" ? "ice-cancel" : "ice"
        print("Audio E2E: \(role) \(phase) after \(startedAt.duration(to: .now)), joins=\(joined)")
        return phase
    }

    mutating func shouldReject() -> Bool {
        let now = ContinuousClock.now
        guard let rejectedAt else {
            rejectedAt = now
            return true
        }
        if retry == nil {
            let elapsed = rejectedAt.duration(to: now)
            retry = elapsed
            print("Audio E2E: ICE preparation retried after \(elapsed) (Retry-After \(Self.retryAfter) s)")
        }
        return false
    }

    static func respond(_ connection: NWConnection) async throws {
        try await AudioE2EWorkerHTTP.respond(connection, status: 429, body: ["code": "api_rate_limited"],
            retryAfter: retryAfter)
    }
}

/// Test composition uses the shipped engine and permits host loopback candidates.
func makeAudioE2EWebRTCEngine(
    relayOnly: Bool = false, includeLoopback: Bool = true, observesAudioTiming: Bool = false
) -> WebRTCNativeEngine {
    WebRTCNativeEngine(iceServers: [], includeLoopback: includeLoopback, relayOnly: relayOnly,
                       observesAudioTiming: observesAudioTiming)
}
