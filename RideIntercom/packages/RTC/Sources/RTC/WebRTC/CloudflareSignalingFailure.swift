import Foundation

extension CloudflareRealtimeSignalingClient {
    public enum SessionCreateFailureReason: String, Decodable, Sendable {
        case authorizationRejected = "authorization_rejected"
        case resourceUnavailable = "resource_unavailable"
        case httpError = "http_error"
        case timeout
        case noResponse = "no_response"
        case unexpectedResponse = "unexpected_response"
    }

    enum JoinFailureStage: String, Decodable {
        case createSession = "create_session"
        case persistMember = "persist_member"
        case establishDataChannel = "establish_data_channel"
        case persistChannels = "persist_channels"
    }

    enum Failure: Error, LocalizedError {
        case invalidConfiguration, invalidResponse, accountInUse, deviceCredentialRejected
        case peerSnapshotChanged, servicePaused, rateLimited(retryAfter: Int), http(Int)
        case joinRejected(JoinFailureStage, cause: SessionCreateFailureReason?)

        init(httpStatus: Int) {
            self = httpStatus == 401 ? .deviceCredentialRejected : .http(httpStatus)
        }

        var rateLimitWait: Int? {
            guard case .rateLimited(let seconds) = self else { return nil }
            return seconds
        }

        static func renewalDelay(after error: Error, backoff: Double) -> Double? {
            switch error {
            case Failure.rateLimited(let retryAfter): max(backoff, Double(retryAfter))
            case Failure.servicePaused: backoff
            case Failure.http(let code) where (500..<600).contains(code): backoff
            case is URLError: backoff
            default: nil
            }
        }

        var errorDescription: String? {
            if case .servicePaused = self { return String(localized: "Internet calling is paused.") }
            return diagnosticDescription
        }

        var diagnosticDescription: String {
            switch self {
            case .invalidConfiguration: "A secure Worker URL and device token are required"
            case .invalidResponse: "Invalid Cloudflare response"
            case .accountInUse:
                "This account already has an Internet call. End the existing call, then try again. "
                    + "If the other device lost its connection, wait for that call to expire."
            case .peerSnapshotChanged: "Cloudflare peer snapshot changed"
            case .servicePaused: "Internet calling is paused."
            case .deviceCredentialRejected: "Device credential rejected"
            case .rateLimited: "Cloudflare Worker rejected request (HTTP 429)"
            case .http(let code): "Cloudflare Worker rejected request (HTTP \(code))"
            case .joinRejected(let stage, let cause):
                "HTTP 502 · \(stage.rawValue)" + (cause.map { " · \($0.rawValue)" } ?? "")
            }
        }
    }
}
