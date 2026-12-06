import CryptoKit
import Foundation
import RTC
import Testing
@testable import RideIntercom

@MainActor @Suite(.serialized)
struct AccountDirectCallTests {
    @Test func multipleDevicesResolveOneCallAndAccountAddressAcceptsAnotherDevice() throws {
        let fixture = AccountCallFixture(); defer { fixture.disconnect() }
        let firstPeer = try fixture.peer("alice-phone", account: "a")
        let secondPeer = try fixture.peer("bob-phone", account: "b")
        let secondPeerSecondDevice = try fixture.peer("bob-tablet", account: "b")
        let thirdPeer = try fixture.peer("charlie", account: "c")
        try fixture.introduce(secondPeer, to: firstPeer); try fixture.introduce(secondPeerSecondDevice, to: firstPeer)
        try fixture.introduce(firstPeer, to: secondPeerSecondDevice)
        let user = try #require(firstPeer.viewModel.savedRemoteUsers.first)
        #expect(user.memberIDs.count == 2)
        firstPeer.viewModel.disconnect()
        #expect(firstPeer.viewModel.selectUser(user.id))
        let direct = try #require(firstPeer.viewModel.selectedGroup)
        #expect(direct.kind == .direct)
        let url = try #require(firstPeer.viewModel.makeSelectedGroupInviteURL())
        try secondPeerSecondDevice.viewModel.acceptInviteURL(url)
        #expect(secondPeerSecondDevice.viewModel.selectedGroup?.kind == .direct)
        #expect(secondPeerSecondDevice.viewModel.selectedGroup?.id == direct.id)
        #expect(
            try firstPeer.viewModel.groupRepository.credential(for: direct.id)
                == secondPeerSecondDevice.viewModel.groupRepository.credential(for: direct.id))
        #expect(
            secondPeerSecondDevice.viewModel.selectUser(
                try #require(secondPeerSecondDevice.viewModel.savedRemoteUsers.first).id))
        #expect(secondPeerSecondDevice.viewModel.selectedGroup?.id == direct.id)
        let snapshot = thirdPeer.groupStore.snapshot
        #expect(throws: GroupInviteTokenError.wrongRecipient) { try thirdPeer.viewModel.acceptInviteURL(url) }
        #expect(thirdPeer.viewModel.groupErrorMessage == "This call invitation is addressed to another rider.")
        #expect(thirdPeer.groupStore.snapshot == snapshot)
    }

    @Test func accountInvitationWithoutDeviceRegistrationDoesNotReportAnotherRecipient() throws {
        let fixture = AccountCallFixture(); defer { fixture.disconnect() }
        let author = try fixture.peer("alice-phone", account: "a")
        let recipient = try fixture.peer("bob-phone", account: "b")
        let authorModel = author.viewModel
        try fixture.introduce(recipient, to: author)
        authorModel.disconnect()
        let contact = try #require(authorModel.savedRemoteUsers.first)
        try #require(authorModel.selectUser(contact.id, connectIfIdle: false))
        let url = try #require(authorModel.makeSelectedGroupInviteURL())

        let unregistered = AppTestSupport.makeHarness(groups: [], localMemberID: "bob-new-phone")
        let model = unregistered.viewModel
        defer { model.disconnect() }
        try #require(model.hasCurrentAccountAccess && model.localAccountPrincipal == nil)
        let snapshot = unregistered.groupStore.snapshot
        #expect(throws: GroupInviteTokenError.accountVerificationRequired) { try model.acceptInviteURL(url) }
        #expect(model.groupErrorMessage == "Internet calling must be set up before you can open this invitation.")
        #expect(unregistered.groupStore.snapshot == snapshot)
        #expect(model.activeGroupID == nil)
    }

    @Test func expiredRecipientProofDoesNotReportAnotherRecipient() throws {
        let fixture = AccountCallFixture(); defer { fixture.disconnect() }
        let author = try fixture.peer("alice-phone", account: "a")
        let recipient = try fixture.peer("bob-phone", account: "b")
        try fixture.introduce(recipient, to: author)
        author.viewModel.disconnect()
        let contact = try #require(author.viewModel.savedRemoteUsers.first)
        try #require(author.viewModel.selectUser(contact.id, connectIfIdle: false))
        let url = try #require(author.viewModel.makeSelectedGroupInviteURL())

        let expired = try fixture.peer("bob-old-phone", account: "b", at: Date().addingTimeInterval(-3600))
        let model = expired.viewModel
        let principal = try #require(recipient.viewModel.localAccountPrincipal)
        try #require(model.localAccountPrincipal == principal)
        let signer = try model.internetSettingsStore.invitationSigner(memberID: model.localMemberIdentity.memberID)
        try #require(signer.principal == nil)
        let snapshot = expired.groupStore.snapshot
        #expect(throws: GroupInviteTokenError.accountVerificationRequired) { try model.acceptInviteURL(url) }
        #expect(model.groupErrorMessage == "Internet calling must be set up before you can open this invitation.")
        #expect(expired.groupStore.snapshot == snapshot)
        #expect(model.activeGroupID == nil)
    }

    @Test func onlyTheOtherAccountCanEnrollADeviceAndRemovalEndsTheAccountCall() throws {
        let testFixture = AccountCallFixture(); defer { testFixture.disconnect() }
        let firstPeer = try testFixture.peer("a", account: "a"), secondPeer = try testFixture.peer("b", account: "b")
        let secondPeerSecondDevice = try testFixture.peer("b2", account: "b"),
            thirdPeer = try testFixture.peer("c", account: "c")
        let firstPeerSecondDevice = try testFixture.peer("a2", account: "a")
        try testFixture.introduce(secondPeer, to: firstPeer)
        let user = try #require(firstPeer.viewModel.savedRemoteUsers.first)
        firstPeer.viewModel.disconnect()
        #expect(firstPeer.viewModel.selectUser(user.id))
        let groupID = try #require(firstPeer.viewModel.selectedGroup?.id)
        let key = try firstPeer.viewModel.groupRepository.credential(for: groupID)
        firstPeer.callSession.authenticate(["b2", "c", "a2", "unverified"])
        #expect(firstPeer.callSession.audioPolicies.last?.peerPolicy == .admittedMemberships([:]))
        try testFixture.deliverProfile(from: thirdPeer, to: firstPeer)
        try testFixture.deliverProfile(from: firstPeerSecondDevice, to: firstPeer)
        try testFixture.deliverProfile(from: secondPeerSecondDevice, to: firstPeer)
        let unverified = try testPeerProfile(firstPeer.viewModel, peerID: "unverified", displayName: "Same name")
        firstPeer.viewModel.handleTransportEvent(.receivedApplicationData(peerID: "unverified",
            message: .init(namespace: SharedDisplayName.namespace, payload: try JSONEncoder().encode(unverified))))
        #expect(
            Set(IntercomViewModel.admittedMemberships(in: firstPeer.viewModel.peerProfiles).keys.map(\.rawValue))
                == ["b2"])
        #expect(Set(try #require(firstPeer.viewModel.selectedGroup).members.map(\.id)) == ["a", "b", "b2"])
        #expect(firstPeer.viewModel.savedUsers.first?.memberIDs == ["b"])
        firstPeer.callSession.authenticate([]); firstPeer.callSession.authenticate(["b2"])
        // No current account certificate: the earlier verified key is sufficient offline.
        try testFixture.deliverProfile(from: secondPeerSecondDevice, to: firstPeer, certified: false)
        #expect(firstPeer.viewModel.peerProfiles["b2"]?.verified != nil)
        #expect(try firstPeer.viewModel.groupRepository.credential(for: groupID) == key)
        firstPeer.callSession.authenticate([]); firstPeer.callSession.authenticate(["b2"])
        let forged = try testPeerProfile(firstPeer.viewModel, peerID: "b2", displayName: "Same name",
            signer: DeviceIdentitySigner(memberID: "b2", key: P256.Signing.PrivateKey()))
        firstPeer.viewModel.handleTransportEvent(.receivedApplicationData(peerID: "b2",
            message: .init(namespace: SharedDisplayName.namespace, payload: try JSONEncoder().encode(forged))))
        #expect(firstPeer.viewModel.peerProfiles["b2"]?.verified == nil)
        // Same device key, but now certified as another account, must not inherit access.
        let b2key = try secondPeerSecondDevice.viewModel.internetSettingsStore.deviceSigningKey()
        let changed = try testIdentityCertificate(signer: testFixture.issuer, userID: String(repeating: "c", count: 64),
            memberID: "b2", deviceKey: IdentityEncoding.encode(b2key.publicKey.x963Representation))
        let changedProfile = try testPeerProfile(firstPeer.viewModel, peerID: "b2", displayName: "Same name",
            signer: DeviceIdentitySigner(memberID: "b2", key: b2key,
                identity: changed.verify(
                    origin: URL(string: "https://account.test")!, trustedIssuerKey: changed.issuerKey)))
        firstPeer.viewModel.handleTransportEvent(.receivedApplicationData(peerID: "b2",
            message: .init(namespace: SharedDisplayName.namespace, payload: try JSONEncoder().encode(changedProfile))))
        #expect(firstPeer.viewModel.peerProfiles["b2"]?.verified == nil)
        #expect(firstPeer.viewModel.groupStorageIssue == nil)
        // The person and their account call are one: deleting them ends and removes the call.
        #expect(firstPeer.viewModel.removeSavedUser(user.id))
        #expect(firstPeer.viewModel.savedUsers.isEmpty)
        #expect(firstPeer.viewModel.activeGroupID == nil && firstPeer.viewModel.selectedGroup == nil)
        #expect(!firstPeer.viewModel.groups.contains { $0.id == groupID })
        #expect(try firstPeer.viewModel.groupRepository.credential(for: groupID) == nil)
    }

    @Test func foreignCertificationAndFailedPersistenceNeverGrantAudio() throws {
        let testFixture = AccountCallFixture(); defer { testFixture.disconnect() }
        let firstPeer = try testFixture.peer("a", account: "a"), secondPeer = try testFixture.peer("b", account: "b")
        let secondPeerSecondDevice = try testFixture.peer("b2", account: "b")
        try testFixture.introduce(secondPeer, to: firstPeer)
        firstPeer.viewModel.disconnect()
        #expect(firstPeer.viewModel.selectUser(try #require(firstPeer.viewModel.savedRemoteUsers.first).id))
        let id = try #require(firstPeer.viewModel.selectedGroup?.id)
        let key = try firstPeer.viewModel.groupRepository.credential(for: id)
        let old = firstPeer.groupStore.snapshot
        firstPeer.callSession.authenticate(["b2"])
        let deviceKey = try secondPeerSecondDevice.viewModel.internetSettingsStore.deviceSigningKey()
        let foreign = try testIdentityCertificate(
            signer: P256.Signing.PrivateKey(), userID: String(repeating: "b", count: 64),
            memberID: "b2", deviceKey: IdentityEncoding.encode(deviceKey.publicKey.x963Representation))
        let forged = try testPeerProfile(firstPeer.viewModel, peerID: "b2", displayName: "Friend",
            signer: DeviceIdentitySigner(memberID: "b2", key: deviceKey,
                identity: foreign.verify(
                    origin: URL(string: "https://account.test")!, trustedIssuerKey: foreign.issuerKey)))
        firstPeer.viewModel.handleTransportEvent(.receivedApplicationData(peerID: "b2",
            message: .init(namespace: SharedDisplayName.namespace, payload: try JSONEncoder().encode(forged))))
        #expect(firstPeer.viewModel.peerProfiles["b2"]?.verified == nil)
        #expect(firstPeer.groupStore.snapshot == old)
        firstPeer.groupStore.failSaving = true
        try testFixture.deliverProfile(from: secondPeerSecondDevice, to: firstPeer)
        #expect(firstPeer.groupStore.snapshot == old)
        #expect(firstPeer.viewModel.selectedGroup?.id == id)
        #expect(firstPeer.viewModel.peerProfiles["b2"]?.verified == nil)
        #expect(firstPeer.callSession.audioPolicies.last?.peerPolicy == .admittedMemberships([:]))
        firstPeer.groupStore.failSaving = false
        // Reload reopens the repository after an uncertain commit failure.
        _ = try firstPeer.viewModel.groupRepository.load(localMemberID: "a")
        #expect(try firstPeer.viewModel.groupRepository.credential(for: id) == key)
    }

    @Test func simultaneousInvitationsConvergeByAccountInsteadOfDeviceOrdering() throws {
        let testFixture = AccountCallFixture(); defer { testFixture.disconnect() }
        let firstPeer = try testFixture.peer("z-device", account: "a"),
            secondPeer = try testFixture.peer("a-device", account: "b")
        try testFixture.introduce(secondPeer, to: firstPeer); try testFixture.introduce(firstPeer, to: secondPeer)
        #expect(firstPeer.viewModel.selectUser(try #require(firstPeer.viewModel.savedRemoteUsers.first).id))
        #expect(secondPeer.viewModel.selectUser(try #require(secondPeer.viewModel.savedRemoteUsers.first).id))
        let id = try #require(firstPeer.viewModel.selectedGroup?.id)
        let originalA = try firstPeer.viewModel.groupRepository.credential(for: id)
        let originalB = try secondPeer.viewModel.groupRepository.credential(for: id)
        let initiallyMatched = originalA != nil && originalA == originalB
        #expect(initiallyMatched)
        try secondPeer.viewModel.groupRepository.save(
            secondPeer.viewModel.groups, credential: .init(groupID: id, secret: "conflicting-account-call-fixture"))
        let firstInviteURL = try #require(firstPeer.viewModel.makeSelectedGroupInviteURL()),
            secondInviteURL = try #require(secondPeer.viewModel.makeSelectedGroupInviteURL())
        let winner = try firstPeer.viewModel.groupRepository.credential(for: id)
        firstPeer.viewModel.disconnect(); secondPeer.viewModel.disconnect()
        try firstPeer.viewModel.acceptInviteURL(secondInviteURL)
        try secondPeer.viewModel.acceptInviteURL(firstInviteURL)
        #expect(try firstPeer.viewModel.groupRepository.credential(for: id) == winner)
        #expect(try secondPeer.viewModel.groupRepository.credential(for: id) == winner)
    }

}

extension AccountDirectCallTests {
    @Test func removingAContactRequiresNewPeopleRegistrationBeforeSharingTheCallAgain() throws {
        let fixture = AccountCallFixture(); defer { fixture.disconnect() }
        let author = try fixture.peer("alice-phone", account: "a")
        let recipient = try fixture.peer("bob-phone", account: "b")
        let inviter = author.viewModel, invitee = recipient.viewModel
        let firstRegistration = try beginPeopleRegistration(from: inviter, to: invitee)
        let oldConfirmation = try confirmPeopleRegistration(firstRegistration, from: inviter, to: invitee)
        let user = try #require(inviter.savedRemoteUsers.first)
        try #require(inviter.selectUser(user.id, connectIfIdle: false))
        let callID = try #require(inviter.selectedGroup?.id)
        let used = try #require(inviter.makeSelectedGroupInviteURL())
        try invitee.acceptInviteURL(used, connectIfIdle: false)
        let unopened = try #require(inviter.makeSelectedGroupInviteURL())
        let formerContact = try #require(invitee.savedRemoteUsers.first)
        try #require(invitee.removeSavedUser(formerContact.id))
        let reopened = try fixture.restart(recipient).viewModel
        let reshared = try #require(inviter.makeSelectedGroupInviteURL())

        expectRemovedLinksRejected([used, unopened, reshared], on: reopened)
        #expect(reopened.savedRemoteUsers.isEmpty)
        #expect(reopened.groups.allSatisfy { $0.kind != .direct })
        #expect(try reopened.groupRepository.credential(for: callID) == nil)
        #expect(throws: ContactInvitationError.unavailable) { try reopened.receiveContactReplyURL(oldConfirmation) }

        try #require(inviter.createTalkGroup(name: "Regular Group"))
        let regularLink = try #require(inviter.makeSelectedGroupInviteURL())
        let regularID = try #require(inviter.selectedGroup?.id)
        try reopened.acceptInviteURL(regularLink, connectIfIdle: false)
        #expect(reopened.regularGroups.contains { $0.id == regularID })
        #expect(reopened.savedRemoteUsers.isEmpty)
        inviter.disconnect()
        try #require(inviter.selectUser(user.id, connectIfIdle: false))
        let registration = try beginPeopleRegistration(from: reopened, to: inviter)
        let beforeConfirmation = try #require(inviter.makeSelectedGroupInviteURL())
        #expect(throws: GroupInviteTokenError.contactRegistrationRequired) {
            try reopened.acceptInviteURL(beforeConfirmation, connectIfIdle: false)
        }
        _ = try confirmPeopleRegistration(registration, from: reopened, to: inviter)
        reopened.reloadSavedGroups()

        let saved = try #require(reopened.savedRemoteUsers.first)
        #expect(saved.id != formerContact.id)
        #expect(reopened.selectUser(saved.id, connectIfIdle: false))
        #expect(reopened.selectedGroup?.id == callID)
        #expect(try reopened.groupRepository.credential(for: callID) == inviter.groupRepository.credential(for: callID))
        let fresh = try #require(inviter.makeSelectedGroupInviteURL())
        try reopened.acceptInviteURL(fresh, connectIfIdle: false)
        expectRemovedLinksRejected([unopened, reshared], on: reopened)
    }

    @Test(arguments: [false, true], [false, true])
    func pendingPeopleInvitationCannotRestoreAContactDeletedAfterItWasShared(
        legacyInvitation: Bool, attachesGroup: Bool
    ) throws {
        let fixture = AccountCallFixture(); defer { fixture.disconnect() }
        let sender = try fixture.peer("alice-phone", account: "a")
        let former = try fixture.peer("bob-phone", account: "b").viewModel
        let unrelated = try fixture.peer("charlie-phone", account: "c").viewModel
        let model = sender.viewModel
        let originalRegistration = try beginPeopleRegistration(from: model, to: former)
        _ = try confirmPeopleRegistration(originalRegistration, from: model, to: former)
        let formerID = try #require(model.savedRemoteUsers.first?.id)

        let groupID = attachesGroup ? UUID() : nil
        let pending: URL
        if let groupID {
            pending = try prepareGroupPeopleInvitation(from: model, groupID: groupID).url
        } else {
            pending = try #require(model.makeContactInviteURL())
        }
        let token = try GroupInviteTokenCodec.decodeJoinURL(pending, contactBootstrap: true)
        let id = try #require(token.directInvitation?.context.id)
        #expect(token.invitedGroup?.id == groupID)
        #expect(model.contactInvitationRecord(id)?.issueSequence != nil)
        if legacyInvitation {
            var older = sender.groupStore.snapshot
            older.version = 32
            older.contactInvitationSequence = 0
            for index in older.contactInvitations.indices { older.contactInvitations[index].issueSequence = nil }
            sender.groupStore.snapshot = try GroupSnapshot.decode(older.encoded())
            model.reloadSavedGroups()
        }
        try #require(model.removeSavedUser(formerID))
        let reopened = try fixture.restart(sender).viewModel
        try former.acceptContactInviteURL(pending)
        let reply = try former.contactReplyURLForSharing(id, expectedAccountAccessID: former.accountAccessID)
        let before = sender.groupStore.snapshot
        #expect(throws: GroupInviteTokenError.contactRegistrationRequired) {
            try reopened.receiveContactReplyURL(reply)
        }
        #expect(sender.groupStore.snapshot == before)
        #expect(reopened.savedRemoteUsers.isEmpty)
        #expect(reopened.groupStorageIssue == nil)

        unrelated.contactSessionFactory = { RecordingCallSession() }
        try unrelated.acceptContactInviteURL(pending)
        let unrelatedReply = try unrelated.contactReplyURLForSharing(
            id, expectedAccountAccessID: unrelated.accountAccessID)
        try reopened.receiveContactReplyURL(unrelatedReply)
        #expect(reopened.savedRemoteUsers.map(\.principal) == [unrelated.localAccountPrincipal])

        try confirmFreshPeopleInvitation(from: reopened, to: former, groupID: groupID, preserving: unrelated)
    }

    private func confirmFreshPeopleInvitation(
        from reopened: IntercomViewModel, to former: IntercomViewModel, groupID: UUID?,
        preserving unrelated: IntercomViewModel
    ) throws {
        let fresh: UUID
        if let groupID {
            let share = try prepareGroupPeopleInvitation(from: reopened, groupID: groupID)
            try former.acceptContactInviteURL(share.url)
            fresh = share.id
        } else {
            fresh = try beginPeopleRegistration(from: reopened, to: former)
        }
        _ = try confirmPeopleRegistration(fresh, from: reopened, to: former)
        #expect(reopened.savedRemoteUsers.contains { $0.principal == former.localAccountPrincipal })
        if let groupID {
            let group = try #require(reopened.regularGroups.first { $0.id == groupID })
            let members = Set(group.members.map(\.id))
            #expect(members.contains(former.localMemberIdentity.memberID))
            #expect(members.contains(unrelated.localMemberIdentity.memberID))
        }
    }

    private func prepareGroupPeopleInvitation(
        from sender: IntercomViewModel, groupID: UUID
    ) throws -> PreparedContactInvitationShare {
        sender.contactSessionFactory = { RecordingCallSession() }
        let draft = GroupInvitationDraft(name: "New rider", suggestedName: "Rider")
        let creating = !sender.regularGroups.contains { $0.id == groupID }
        let saved = sender.saveGroupInvitations(
            groupID: groupID, creating: creating, name: "Riders", selected: [], newPeople: [draft])
        try #require(saved == groupID)
        if creating { sender.disconnect() }
        let person = try #require(sender.groupInvitationPeople(groupID).first { $0.id == draft.id })
        return try sender.prepareContactPersonShare(person.person.id, expectedAccountAccessID: sender.accountAccessID)
    }

    private func expectRemovedLinksRejected(_ links: [URL], on model: IntercomViewModel) {
        for link in links {
            #expect(throws: GroupInviteTokenError.contactRegistrationRequired) {
                try model.acceptInviteURL(link, connectIfIdle: false)
            }
        }
    }

    private func beginPeopleRegistration(
        from sender: IntercomViewModel, to receiver: IntercomViewModel
    ) throws -> UUID {
        sender.contactSessionFactory = { RecordingCallSession() }
        receiver.contactSessionFactory = { RecordingCallSession() }
        sender.beginContactInvitationPresentation()
        guard case .person(let personID) = sender.contactInvitationPresentation else {
            throw ContactInvitationError.unavailable
        }
        try #require(sender.saveContactPerson(personID, name: "Alice"))
        let share = try sender.prepareContactPersonShare(personID, expectedAccountAccessID: sender.accountAccessID)
        try receiver.acceptContactInviteURL(share.url)
        return share.id
    }

    private func confirmPeopleRegistration(
        _ id: UUID, from sender: IntercomViewModel, to receiver: IntercomViewModel
    ) throws -> URL {
        let reply = try receiver.contactReplyURLForSharing(id, expectedAccountAccessID: receiver.accountAccessID)
        try sender.receiveContactReplyURL(reply)
        let confirmation = try sender.contactReplyURLForSharing(id, expectedAccountAccessID: sender.accountAccessID)
        try receiver.receiveContactReplyURL(confirmation)
        return confirmation
    }
}
