#if DEBUG && RIDEINTERCOM_VALIDATION && (targetEnvironment(simulator) || os(macOS))
import Foundation
import RTC
@_spi(Validation) import RTCNativeWebRTC

@MainActor
enum LoopbackWebRTCCallFixture {
    static func session(memberID: String, port: UInt16, token: String) -> RideIntercomCallSessionAdapter? {
        guard port > 0, let url = URL(string: "http://127.0.0.1:\(port)") else { return nil }
        let configuration = CloudflareRealtimeConfiguration(workerURL: url, accessToken: token)
        return RideIntercomCallSessionAdapter(memberID: memberID, internetConfiguration: configuration) { routes, _ in
            RTC.CallSessionFactory.makeSession(.init(
                routeConfiguration: .init(enabledRoutes: routes, preferredRoute: .webRTC),
                webRTC: .init(cloudflareConfigurationProvider: { _ in configuration },
                              engineFactory: { WebRTCNativeEngine(iceServers: [], includeLoopback: true) })))
        }
    }
}
#endif
