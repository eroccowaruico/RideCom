import Foundation
import Logging

/// Why an invitation link was not taken. The notice shown to the person and the reason written
/// to the log come from this one classification, so they cannot name different causes.
enum InviteRejection: String {
    case expired
    case retiredGroupLink = "retired_group_link"
    case contactRegistrationRequired = "contact_registration_required"
    case unsupportedVersion = "unsupported_version"
    case unverified
    case wrongRecipient = "wrong_recipient"
    case incompatibleCall = "incompatible_call"
    case activeGroupKeyChanged = "active_group_key_changed"
    case accountVerificationRequired = "account_verification_required"
    case storageUnavailable = "storage_unavailable"
    case conflictingDirectInvitation = "conflicting_direct_invitation"
    case other

    init(_ error: any Error) {
        guard let error = error as? GroupInviteTokenError else {
            self = error as? IntercomGroupError == .storageUnavailable ? .storageUnavailable : .other
            return
        }
        self.init(error)
    }

    private init(_ error: GroupInviteTokenError) {
        switch error {
        case .expired: self = .expired
        case .retiredGroupLink: self = .retiredGroupLink
        case .contactRegistrationRequired: self = .contactRegistrationRequired
        case .unsupportedVersion: self = .unsupportedVersion
        case .invalidURL, .invalidTokenEncoding, .invalidSignature: self = .unverified
        case .wrongRecipient: self = .wrongRecipient
        case .incompatibleCall: self = .incompatibleCall
        case .activeGroupKeyChanged: self = .activeGroupKeyChanged
        case .accountVerificationRequired: self = .accountVerificationRequired
        default: self = .other
        }
    }

    /// The notice when the failing step did not already give its own reason and recovery action.
    var notice: String {
        switch self {
        case .expired: "This invitation has expired. Ask the sender for a new invitation."
        case .retiredGroupLink: "This invitation has already been used. Ask the sender for a new invitation."
        case .contactRegistrationRequired:
            "This call invitation is no longer valid. Add the person again from Users."
        case .unsupportedVersion:
            "This invitation uses a different app version. Update RideCom and ask for a new invitation."
        case .unverified: "This invitation could not be verified. Ask the sender for a new invitation."
        case .accountVerificationRequired:
            "Internet calling must be set up before you can open this invitation."
        case .wrongRecipient: "This call invitation is addressed to another rider."
        case .incompatibleCall: "This invitation cannot change an individual call into a group."
        case .activeGroupKeyChanged: "This invitation changes the active group key. Disconnect before opening it again."
        default:
            "This invitation could not be opened or saved. Check your account and saved groups, "
                + "then open the link again."
        }
    }
}

/// Invitation deep-link log metadata. Records only the outcome category, never the token or raw group ID.
enum InviteDeepLinkLog {
    static func accepted(groupID: UUID, kind: IntercomGroup.Kind) -> Logging.Logger.Metadata {
        .event("app.deeplink.invite.accepted", ["groupID": "\(groupID.uuidString)", "kind": "\(kind.rawValue)"])
    }

    static func rejected(_ rejection: InviteRejection) -> Logging.Logger.Metadata {
        .event("app.deeplink.invite.rejected", ["reason": "\(rejection.rawValue)"])
    }
}
