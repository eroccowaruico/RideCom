#if os(macOS)
import Foundation
import XCTest

extension AudioE2ETests {
    func testServeNotificationMediaOverLoopback() async throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["AUDIO_E2E_NOTIFICATION_MEDIA"] == "1")
        let token = try XCTUnwrap(environment["AUDIO_E2E_NOTIFICATION_MEDIA_TOKEN"])
        XCTAssertNotNil(UUID(uuidString: token))
        let worker = try AudioE2EWorker(port: 0, run: token, room: nil,
            allowedPeers: ["ui-notification-sender", "ui-notification-receiver"])
        try await worker.start()
        addTeardownBlock { await worker.stop() }
        let listening = await worker.listeningPort
        let port = try XCTUnwrap(listening)
        FileHandle.standardOutput.write(Data("RIDE_NOTIFICATION_MEDIA_LISTENER \(port)\n".utf8))
        try await Task.sleep(for: .seconds(240))
    }
}
#endif
