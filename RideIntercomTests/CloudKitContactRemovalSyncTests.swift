import CloudKit
import Foundation
import Testing
@testable import RideIntercom

extension CloudKitBackupSessionTests {
    @Test(arguments: [false, true])
    func aCloudContactDeletionReachesOnlyTheSameRegistration(reRegistered: Bool) async throws {
        let scenario = try ReplacementScenario(); defer { scenario.fixture.disconnect() }
        let origin = scenario.old.viewModel
        let restored = scenario.replacement.viewModel
        restored.networkPathIsAvailable = false
        for model in [origin, restored] { model.groupDeliveryClient = nil }
        let cloud = CloudAccountFixture(account: "same-account")
        let source = cloud.session(), destination = cloud.session()
        let originApp = AppCallOwner(account: origin.accountSession, viewModel: origin,
                                     widgetDestinationStore: .init(fileURL: nil), backupSession: source)
        let restoredApp = AppCallOwner(account: restored.accountSession, viewModel: restored,
                                       widgetDestinationStore: .init(fileURL: nil), backupSession: destination)
        await source.task?.value
        await destination.task?.value
        await origin.callRelationshipBackupSync?.task?.value
        let now = Date().timeIntervalSince1970
        let original = try #require(try await cloud.store.load(as: scenario.oldSigner, now: now)?.backup)
        let plan = try scenario.confirmedRestore()
        let direct = ConfirmedCallRestore(owner: plan.owner, previousMemberID: plan.previousMemberID, users: plan.users,
                                          calls: plan.calls.filter { $0.context.record.kind == .direct })
        try await destination.restore(direct, from: original)
        let separate = try IntercomGroup(name: "Separate local group",
            members: [.init(id: restored.localMemberIdentity.memberID, displayName: "Rider")])
        try #require(restored.commitGroups(restored.groups + [separate]))
        await restored.callRelationshipBackupSync?.task?.value
        try #require(restored.savedRemoteUsers.contains { $0.id == scenario.savedPersonID })
        try configureIncomingPermission(for: scenario.savedPersonID, in: restored)
        #expect(restored.notifications.allowsIncoming(from: scenario.savedPersonID))

        try #require(originApp.viewModel?.removeSavedUser(scenario.savedPersonID) == true)
        await origin.callRelationshipBackupSync?.task?.value
        let updated = try #require(try await cloud.store.load(as: scenario.oldSigner, now: now)?.backup)
        #expect(updated.contacts.isEmpty)
        #expect(updated.groups == original.groups)
        try #require(updated.contactRemovals.count == 1)

        if reRegistered {
            try await confirmNewRegistrationSurvives(scenario, app: restoredApp, original: original)
            return
        }
        await foregroundAfterAccountChange(restoredApp, contactID: scenario.savedPersonID, destination: destination,
                                           cloud: cloud, restored: restored)
        try await verifyRestoredContactIsRemoved(scenario, destination: destination, stored: direct,
                                                separate: separate, original: original)
    }

    private func verifyRebuiltCandidateCannotOverwriteRemoval(
        _ scenario: ReplacementScenario, cloud: CloudAccountFixture, original: CallRelationshipBackup
    ) async throws {
        let restored = scenario.replacement.viewModel
        let signer = try #require(try restored.callRelationshipBackupSigner())
        let now = Date().timeIntervalSince1970
        let rebuilt = try restored.groupRepository.callRelationshipBackup(as: signer, now: now)
        let person = try #require(rebuilt.contacts.first)
        let originalRegistration = try #require(original.contacts.first?.confirmedRegistrationID)
        let originalGeneration = CloudContactRemoval.generation(
            owner: original.owner, peer: person.principal, registration: originalRegistration)
        #expect(person.restoredContactGeneration == originalGeneration)
        #expect(person.confirmedRegistrationID == nil && person.restoreDiscoverySeed == nil)
        let checked = try #require(try await cloud.store.load(as: signer, now: now))
        await #expect(throws: CloudKitCallRelationshipBackupStore.Failure.removedContact) {
            try await cloud.store.save(rebuilt, replacing: checked, as: signer, now: now)
        }
    }

    private func verifyRestoredContactIsRemoved(
        _ scenario: ReplacementScenario, destination: CloudKitCallRelationshipBackupSession,
        stored: ConfirmedCallRestore, separate: IntercomGroup, original: CallRelationshipBackup
    ) async throws {
        let restored = scenario.replacement.viewModel
        let removedKey = try restored.groupRepository.credential(for: scenario.directID) == nil
        #expect(removedKey)
        #expect(restored.savedRemoteUsers.isEmpty)
        #expect(restored.groups.map(\.id) == [separate.id])
        #expect(!restored.notifications.allowsIncoming(from: scenario.savedPersonID))
        let persistedPermission = try restored.internetSettingsStore.notificationPermissions()
            .first { $0.owner == original.owner }
        #expect(persistedPermission?.allowsIncoming != true)
        #expect(!restored.startCall(to: .user(scenario.savedPersonID), accountAccessID: restored.accountAccessID))
        restored.disconnect()
        await #expect(throws: CloudKitCallRelationshipBackupSession.Failure.backupChanged) {
            try await destination.restore(stored, from: original)
        }
    }

    private func confirmNewRegistrationSurvives(
        _ scenario: ReplacementScenario, app: AppCallOwner, original: CallRelationshipBackup
    ) async throws {
        let restored = scenario.replacement.viewModel
        let group = try scenario.fixture.completeGroupContactRegistration(
            from: scenario.other, to: scenario.replacement)
        app.systemSurfaceIsForeground = true
        await restored.callRelationshipBackupSync?.task?.value
        let person = try #require(restored.savedRemoteUsers.first)
        try #require(restored.selectUser(person.id, connectIfIdle: false))
        let signer = try #require(try restored.callRelationshipBackupSigner())
        let now = Date().timeIntervalSince1970
        let local = try restored.groupRepository.callRelationshipBackup(as: signer, now: now)
        let contact = try #require(local.contacts.first)
        let generation = try #require(contact.confirmedRegistrationID)
        #expect(generation != original.contacts.first?.confirmedRegistrationID)
        #expect(restored.groups.contains { $0.id == group })
        let started = restored.startCall(to: .user(person.id), accountAccessID: restored.accountAccessID)
        #expect(started)
    }

    private func foregroundAfterAccountChange(_ restoredApp: AppCallOwner, contactID: UUID,
                                              destination: CloudKitCallRelationshipBackupSession,
                                              cloud: CloudAccountFixture, restored: IntercomViewModel) async {
        cloud.accountAfterRead = "unrelated-account"
        restoredApp.systemSurfaceIsForeground = true
        await restored.callRelationshipBackupSync?.task?.value
        #expect(restored.savedRemoteUsers.contains { $0.id == contactID })
        #expect(restored.notifications.allowsIncoming(from: contactID))

        cloud.account = "same-account"
        restoredApp.systemSurfaceIsForeground = false
        restoredApp.systemSurfaceIsForeground = true
        await destination.task?.value
        await restored.callRelationshipBackupSync?.task?.value
    }

    @Test func aCloudRemovalThatExceedsRecordCapacityDoesNotOverwriteThePreviousBackup() async throws {
        let scenario = try ReplacementScenario(); defer { scenario.fixture.disconnect() }
        let now = Date().timeIntervalSince1970
        let backup = try scenario.old.viewModel.groupRepository.callRelationshipBackup(as: scenario.oldSigner, now: now)
        let cloud = CloudAccountFixture(account: "same-account")
        let saved = try await cloud.store.save(backup, replacing: nil, as: scenario.oldSigner, now: now)
        let previous = Set((0..<14_000).map { String(format: "%064llx", UInt64($0)) })
        let full = try await cloud.store.saveContactRemovals(previous, from: saved, as: scenario.oldSigner, now: now)
        let extra = Set((14_000..<16_000).map { String(format: "%064llx", UInt64($0)) })
        await #expect(throws: CloudKitCallRelationshipBackupStore.Failure.payloadTooLarge) {
            try await cloud.store.saveContactRemovals(extra, from: full, as: scenario.oldSigner, now: now)
        }
        #expect(try await cloud.store.load(as: scenario.oldSigner, now: now)?.backup == full.backup)
        #expect(cloud.writtenAccounts.count == 2)
    }

    private func configureIncomingPermission(for id: UUID, in model: IntercomViewModel) throws {
        let access = try #require(model.notifications.access())
        let peer = try #require(model.savedRemoteUsers.first { $0.id == id }?.principal)
        let grant = try testCallNotificationGrant(owner: access.principal, allowedSender: peer)
        try model.notifications.update(id, context: access) {
            $0.receiving = grant
            $0.allowsIncoming = true
        }
    }

    @Test func aCloudRemovalRetriesAfterConflictAndPreservesANewerRegistration() async throws {
        let scenario = try ReplacementScenario(); defer { scenario.fixture.disconnect() }
        let model = scenario.old.viewModel
        model.groupDeliveryClient = nil
        let cloud = CloudAccountFixture(account: "same-account")
        let session = cloud.session()
        let app = AppCallOwner(account: model.accountSession, viewModel: model,
                               widgetDestinationStore: .init(fileURL: nil), backupSession: session)
        await session.task?.value
        await model.callRelationshipBackupSync?.task?.value
        let now = Date().timeIntervalSince1970
        let earlier = try #require(try await cloud.store.load(as: scenario.oldSigner, now: now))
        cloud.writeError = CKError(.serverRecordChanged)
        try #require(model.removeSavedUser(scenario.savedPersonID))
        await model.callRelationshipBackupSync?.task?.value
        #expect(model.callRelationshipBackupSync?.status == .retryPending)
        #expect(try await cloud.store.load(as: scenario.oldSigner, now: now)?.backup == earlier.backup)

        cloud.writeError = nil
        try await assertPendingRemovalStaysInItsCloudAccount(cloud, session: session, scenario: scenario)
        let newer = try refreshedRegistration(in: earlier.backup)
        let writer = try #require(try scenario.replacement.viewModel.callRelationshipBackupSigner())
        _ = try await cloud.store.save(newer, replacing: earlier, as: writer, now: now)
        cloud.center.post(name: .CKAccountChanged, object: nil)
        app.systemSurfaceIsForeground = true
        await session.task?.value
        await model.callRelationshipBackupSync?.task?.value
        let merged = try #require(try await cloud.store.load(as: writer, now: now))
        #expect(merged.backup.contacts == newer.contacts)
        #expect(merged.backup.groups == newer.groups)
        #expect(merged.backup.contactRemovals.count == 1)
        await #expect(throws: CloudKitCallRelationshipBackupStore.Failure.removedContact) {
            try await cloud.store.save(earlier.backup, replacing: merged, as: writer, now: now)
        }
        #expect(try await cloud.store.load(as: writer, now: now)?.backup == merged.backup)
    }

    private func assertPendingRemovalStaysInItsCloudAccount(
        _ cloud: CloudAccountFixture, session: CloudKitCallRelationshipBackupSession, scenario: ReplacementScenario
    ) async throws {
        let source = scenario.old
        let snapshot = try GroupSnapshot.decode(source.groupStore.snapshot.encoded())
        try #require(snapshot.cloudContactRemovals.count == 1)
        source.groupStore.snapshot = snapshot
        source.viewModel.reloadSavedGroups()
        cloud.records["unrelated-account"] = cloud.records["same-account"]
        cloud.account = "unrelated-account"
        cloud.center.post(name: .CKAccountChanged, object: nil)
        await session.task?.value
        await source.viewModel.callRelationshipBackupSync?.task?.value
        #expect(!cloud.writtenAccounts.contains("unrelated-account"))
        cloud.account = "same-account"
    }

    private func refreshedRegistration(in backup: CallRelationshipBackup) throws -> CallRelationshipBackup {
        let data = try JSONEncoder().encode(backup)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var contacts = try #require(json["contacts"] as? [[String: Any]])
        try #require(contacts.count == 1)
        contacts[0]["confirmedRegistrationID"] = UUID().uuidString
        json["contacts"] = contacts
        return try JSONDecoder().decode(CallRelationshipBackup.self, from: JSONSerialization.data(withJSONObject: json))
    }
}
