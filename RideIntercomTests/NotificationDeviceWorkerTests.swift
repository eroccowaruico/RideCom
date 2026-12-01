#if os(macOS)
import Foundation
import Testing
import UserNotifications
@testable import RideIntercom

extension GroupDeliveryWorkerTests {
    @Test(.timeLimit(.minutes(1))) func acceptedCallNotificationOpensTheSavedCaller() async throws {
        try await withWorker {
            let receiver = GroupDeliveryTestIdentity("call-notice-receiver")
            let sender = GroupDeliveryTestIdentity("call-notice-sender")
            defer { receiver.remove(); sender.remove() }
            try await register(receiver)
            try await register(sender)
            let harness = try receiver.harness(knowing: [sender])
            let model = harness.viewModel
            defer { model.disconnect() }
            let client = InternetAccountClient(session: workerSession())
            let notifications = CallNotifications(
                store: receiver.store, memberID: receiver.memberID, client: client,
                isCurrentUser: { [weak model] in model?.hasCurrentAccountAccess == true },
                contacts: { [weak model] in model?.savedRemoteUsers ?? [] },
                requestAuthorization: { true }, register: {}, unregister: {})
            model.notifications = notifications
            let owner = AppCallOwner(account: model.accountSession, viewModel: model)
            owner.notificationBridge.bind(to: owner)

            await enableDevice(notifications, token: Data(repeating: 21, count: 48))
            try #require(await notifications.setIncomingAllowed(true, contactID: sender.personID))
            let access = try #require(notifications.serviceAccess())
            let grant = try #require(notifications.permission(sender.personID, context: access)?.receiving)
            let author = try #require(try sender.store.notificationAccess(memberID: sender.memberID))
            let requestID = UUID()
            let reply = try await client.sendCallNotification(
                origin: author.origin, token: author.accessToken, capability: grant.capability, requestID: requestID)
            #expect(reply.status == .accepted)
            #expect(reply.requestID == requestID)

            let tap = CallNotificationTap(requestID: requestID, recipientID: access.principal.userID)
            #expect(owner.notificationBridge.presentationOptions(for: tap) == [.banner, .list, .sound])
            #expect(harness.callSession.connectedGroup == nil)
            #expect(await owner.notificationBridge.respond(
                to: tap, actionIdentifier: NotificationSystem.connectActionIdentifier,
                categoryIdentifier: NotificationSystem.callRequestCategoryIdentifier))
            #expect(harness.callSession.connectedGroup?.kind == .direct)
            #expect(harness.callSession.connectedGroup?.members.contains { $0.id == sender.memberID } == true)
        }
    }

    @Test(.timeLimit(.minutes(1))) func lateNotificationAddressChangesCannotUndoCurrentDeviceSettings() async throws {
        try await withWorker {
            let receiver = GroupDeliveryTestIdentity("ordered-device-receiver")
            let sender = GroupDeliveryTestIdentity("ordered-device-sender")
            defer { receiver.remove(); sender.remove() }
            try await register(receiver)
            try await register(sender)
            let client = InternetAccountClient(session: workerSession())
            let access = try #require(try receiver.store.notificationAccess(memberID: receiver.memberID))
            let author = try #require(try sender.store.notificationAccess(memberID: sender.memberID))
            let grant = try await client.issueNotificationGrant(
                origin: access.origin, token: access.accessToken, senderUserID: author.principal.userID)
            let token = Data(repeating: 19, count: 48)
            let notifications = notificationDeviceModel(receiver, client: client)

            await enableDevice(notifications, token: token)
            #expect(try await deliverNotification(grant, from: author, client: client) == .accepted)
            await notifications.disable()
            #expect(!notifications.removalPending)
            await #expect(throws: InternetAccountClient.Failure.self) {
                try await client.registerNotificationDevice(
                    access: access, deviceToken: token, environment: "sandbox", topic: "fixture-app", revision: 1)
            }
            #expect(try await deliverNotification(grant, from: author, client: client) == .noDestinations)

            let reopened = notificationDeviceModel(receiver, client: client)
            await enableDevice(reopened, token: token)
            await #expect(throws: InternetAccountClient.Failure.self) {
                try await client.removeNotificationDevice(access: access, revision: 2)
            }
            #expect(try await deliverNotification(grant, from: author, client: client) == .accepted)

            try await register(receiver)
            let renewed = notificationDeviceModel(receiver, client: client)
            await enableDevice(renewed, token: token)
            await #expect(throws: InternetAccountClient.Failure.self) {
                try await client.removeNotificationDevice(access: access, revision: 5)
            }
            #expect(try await deliverNotification(grant, from: author, client: client) == .accepted)
            let current = try #require(try receiver.store.notificationAccess(memberID: receiver.memberID))
            await #expect(throws: InternetAccountClient.Failure.self) {
                try await client.removeNotificationDevice(access: current, revision: 4)
            }
            try await client.removeNotificationDevice(access: current, revision: 5)
            #expect(try await deliverNotification(grant, from: author, client: client) == .noDestinations)
        }
    }

    private func notificationDeviceModel(
        _ identity: GroupDeliveryTestIdentity, client: InternetAccountClient
    ) -> CallNotifications {
        let store = InternetConnectionSettingsStore(keychain: identity.keychain, namespace: identity.namespace)
        return CallNotifications(store: store, memberID: identity.memberID, client: client,
            isCurrentUser: { true }, contacts: { [] }, requestAuthorization: { true }, register: {}, unregister: {})
    }

    private func enableDevice(_ notifications: CallNotifications, token: Data) async {
        await notifications.enable()
        await notifications.receivedDeviceToken(token, environment: "sandbox", topic: "fixture-app")
        #expect(notifications.receivesNotifications)
    }

    private func deliverNotification(
        _ grant: CallNotificationGrant, from access: CallNotificationServiceAccess, client: InternetAccountClient
    ) async throws -> CallNotificationStatus {
        try await client.sendCallNotification(origin: access.origin, token: access.accessToken,
                                              capability: grant.capability, requestID: UUID()).status
    }
}
#endif
