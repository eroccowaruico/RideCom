import Foundation
import Logging

/// Why an invitation link was not taken. The notice shown to the person and the reason written
/// to the log come from this one classification, so they cannot name different causes.
enum InviteRejection: String {
    case expired
    case retiredGroupLink = "retired_group_link"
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
        switch error {
        case GroupInviteTokenError.expired: self = .expired
        case GroupInviteTokenError.retiredGroupLink: self = .retiredGroupLink
        case GroupInviteTokenError.unsupportedVersion: self = .unsupportedVersion
        case GroupInviteTokenError.invalidURL, GroupInviteTokenError.invalidTokenEncoding,
             GroupInviteTokenError.invalidSignature: self = .unverified
        case GroupInviteTokenError.wrongRecipient: self = .wrongRecipient
        case GroupInviteTokenError.incompatibleCall: self = .incompatibleCall
        case GroupInviteTokenError.activeGroupKeyChanged: self = .activeGroupKeyChanged
        case GroupInviteTokenError.accountVerificationRequired: self = .accountVerificationRequired
        case IntercomGroupError.storageUnavailable: self = .storageUnavailable
        default: self = .other
        }
    }

    /// The notice when the failing step did not already give its own reason and recovery action.
    var notice: String {
        switch self {
        case .expired: "This invitation has expired. Ask the sender for a new invitation."
        case .retiredGroupLink: "This link was already used to join this group. Ask the sender for a new invitation."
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
