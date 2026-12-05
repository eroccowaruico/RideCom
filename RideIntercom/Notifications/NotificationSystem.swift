import Foundation
import UserNotifications
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The only authorization/APNs boundary. Unit and local automation never prompt.
@MainActor
enum NotificationSystem {
    static let callRequestCategoryIdentifier = "RIDEINTERCOM_CALL_REQUEST"
    static let groupInvitationCategoryIdentifier = "RIDEINTERCOM_GROUP_INVITATION"
    static var groupInvitationCategory: UNNotificationCategory {
        .init(identifier: groupInvitationCategoryIdentifier, actions: [], intentIdentifiers: [], options: [])
    }
    static let connectActionIdentifier = "RIDEINTERCOM_CONNECT"
    static let ignoreActionIdentifier = "RIDEINTERCOM_IGNORE"
    /// The expanded notification and Apple Watch offer Connect (opens the app, unlocking first, the same as
    /// tapping the notification) and Ignore (closes it in the background; nothing is sent to the sender).
    static var callRequestCategory: UNNotificationCategory {
        let connect = UNNotificationAction(identifier: connectActionIdentifier, title: String(localized: "Connect"),
            options: [.foreground], icon: UNNotificationActionIcon(systemImageName: "phone.fill"))
        let ignore = UNNotificationAction(identifier: ignoreActionIdentifier, title: String(localized: "Ignore"),
                                          options: [], icon: UNNotificationActionIcon(systemImageName: "xmark"))
        return UNNotificationCategory(identifier: callRequestCategoryIdentifier, actions: [connect, ignore],
                                      intentIdentifiers: [], options: [])
    }
    static var permitsSystemAccess: Bool {
        let environment = ProcessInfo.processInfo.environment
        return SystemSurfaceScope.permitsSystemAccess && environment["RIDEINTERCOM_LOCAL_TESTING"] != "1"
            && environment["XCTestConfigurationFilePath"] == nil && environment["XCTestBundlePath"] == nil
    }
    nonisolated static var permitsValidationResponses: Bool {
        #if DEBUG && RIDEINTERCOM_VALIDATION && targetEnvironment(simulator)
        return NotificationResponseFixture.isRequested
        #else
        return false
        #endif
    }
    static func requestAuthorization() async throws -> Bool {
        guard permitsSystemAccess || permitsValidationResponses else { return false }
        return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }
    static func authorizationGranted() async -> Bool {
        guard permitsSystemAccess || permitsValidationResponses else { return false }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }
    static func register() {
        #if DEBUG && RIDEINTERCOM_VALIDATION && targetEnvironment(simulator)
        if let token = NotificationResponseFixture.registrationToken {
            NotificationResponseFixture.deliverRegisteredToken?(token)
            return
        }
        #endif
        guard permitsSystemAccess else { return }
        #if os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
        #else
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }
    static func acceptsDeviceToken(_ token: Data) -> Bool {
        #if DEBUG && RIDEINTERCOM_VALIDATION && targetEnvironment(simulator)
        if NotificationResponseFixture.registrationToken == token { return true }
        #endif
        return permitsSystemAccess
    }
    static func unregister() {
        guard permitsSystemAccess else { return }
        #if os(macOS)
        NSApplication.shared.unregisterForRemoteNotifications()
        #else
        UIApplication.shared.unregisterForRemoteNotifications()
        #endif
    }
    static var environment: String {
        switch Bundle.main.object(forInfoDictionaryKey: "RideIntercomAPNsEnvironment") as? String {
        case "development": return "sandbox"
        case "production": return "production"
        default:
            #if DEBUG
            return "sandbox"
            #else
            return "production"
            #endif
        }
    }
}
