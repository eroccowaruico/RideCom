#if os(iOS)
import Darwin
import Foundation
import UIKit

@MainActor enum TestCallConsole {
    private nonisolated enum Operation: String, Decodable {
        case action, openInvitation
    }

    private nonisolated struct Request: Decodable {
        let operation: Operation
        let action: String?
        let groupID: String?
        let partnerID: String?
        let duration: Int?
        let invitation: Data?
    }

    static func startIfRequested(in owner: AppCallOwner) {
        guard CommandLine.arguments.dropFirst() == ["--ridecom-test-console"],
              hasConsoleInput() else { return }
        Task {
            guard UIApplication.shared.isProtectedDataAvailable,
                  (try? await owner.verifiedTrialModel()) != nil else {
                reply("unavailable")
                return
            }
            reply("ready")
            for _ in 0..<32 {
                let frame = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(returning: readFrame())
                    }
                }
                guard let frame else { return }
                guard let request = try? JSONDecoder().decode(Request.self, from: frame) else {
                    reply("rejected")
                    return
                }
                let result = try? await run(request, in: owner)
                reply(result ?? "rejected")
            }
        }
    }

    private static func run(_ request: Request, in owner: AppCallOwner) async throws -> String {
        switch request.operation {
        case .action:
            guard let rawAction = request.action, let action = TestCallAction(rawValue: rawAction),
                  request.invitation == nil else { return "rejected" }
            return try await owner.runTestCallAction(
                action, groupID: request.groupID, partnerID: request.partnerID, duration: request.duration
            ) {
                UIApplication.shared.isProtectedDataAvailable || [.status, .mute, .end].contains(action)
            }
        case .openInvitation:
            guard let invitation = request.invitation, request.action == nil,
                  request.groupID == nil, request.partnerID == nil, request.duration == nil else { return "rejected" }
            return try await owner.openTestInvitation(invitation) { UIApplication.shared.isProtectedDataAvailable }
        }
    }

    private static func reply(_ status: String) {
        print("RIDE_TEST_CONSOLE \(status)")
        fflush(nil)
    }

    private nonisolated static func hasConsoleInput() -> Bool {
        var info = stat()
        guard fstat(STDIN_FILENO, &info) == 0 else { return false }
        let type = info.st_mode & S_IFMT
        return type == S_IFIFO || type == S_IFSOCK || isatty(STDIN_FILENO) == 1
    }

    private nonisolated static func readFrame() -> Data? {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(120)
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        var frame = Data()
        var byte: UInt8 = 0
        // Read exactly one frame, leaving later requests in the pipe.
        while frame.count < 12_288, clock.now < deadline {
            guard poll(&input, 1, 500) >= 0 else { return nil }
            if input.revents == 0 { continue }
            guard input.revents & Int16(POLLIN) != 0,
                  read(STDIN_FILENO, &byte, 1) == 1 else { return nil }
            if byte == 0x0a { return frame }
            frame.append(byte)
        }
        return nil
    }
}
#endif
