import CryptoKit
import Foundation
import RTC
import Testing
@testable import RideIntercom

extension AccountDirectCallTests {
    @Test func currentPeopleAcknowledgementRestoresThePreviouslySharedAccountCallBeforeStarting() throws {
        let fixture = AccountCallFixture()
        defer { fixture.disconnect() }
        let creator = try fixture.peer("alice-phone", account: "a")
        let existing = try fixture.peer("bob-phone", account: "b")
        let resuming = try fixture.peer("bob-tablet", account: "b")
        let author = creator.viewModel, other = existing.viewModel, recipient = resuming.viewModel
        for peer in [author, other, recipient] {
            peer.allowsNearbyGroupDelivery = false
            peer.setRTCTransportRoutes([.multipeer])
        }
        for peer in [existing, resuming] {
            try fixture.introduce(peer, to: creator)
            try fixture.introduce(creator, to: peer)
        }
        for peer in [author, other, recipient] { peer.disconnect() }
        let accountCall = try prepareSharedAccountCall(author: author, recipients: [other, recipient])
        let formerPerson = try #require(recipient.savedRemoteUsers.first)
        try #require(recipient.removeSavedUser(formerPerson.id))
        let wasRemoved = try recipient.groupRepository.credential(for: accountCall) == nil
        try #require(wasRemoved)

        try #require(recipient.createTalkGroup(name: "Current ride"))
        let selection = recipient.selectedGroup?.id
        let currentCall = recipient.currentCallReference
        let deadline = recipient.callDisconnectDeadline
        let ordinaryGroups = Set(recipient.regularGroups.map(\.id))
        let invitation = try beginPeopleRegistration(from: author, to: recipient)
        _ = try confirmPeopleRegistration(invitation, from: author, to: recipient)
        let isRegistered = !recipient.savedRemoteUsers.isEmpty
        try #require(isRegistered)
        let sameRouteBeforeStarting = try accountCallRouteMatches(accountCall, on: author, and: recipient)
        #expect(sameRouteBeforeStarting)
        let finishedWithoutSeparateReply = recipient.groupRepository.pendingInvitation(for: accountCall) == nil
        #expect(finishedWithoutSeparateReply)
        let otherRoutePreserved = try accountCallRouteMatches(accountCall, on: author, and: other)
        let groupsPreserved = Set(recipient.regularGroups.map(\.id)) == ordinaryGroups
        let preservesCurrent = recipient.selectedGroup?.id == selection
            && recipient.currentCallReference == currentCall && recipient.callDisconnectDeadline == deadline
        #expect(otherRoutePreserved && groupsPreserved && preservesCurrent)
        recipient.disconnect()
        for peer in [author, recipient] {
            let person = try #require(peer.savedRemoteUsers.first)
            let started = peer.startCall(to: .user(person.id), accountAccessID: peer.accountAccessID)
            #expect(started && peer.activeGroupID == accountCall)
        }
        let sameRouteAfterStarting = try accountCallRouteMatches(accountCall, on: author, and: recipient)
        #expect(sameRouteAfterStarting)
    }

    enum AccountCallOfferCase: CaseIterable, Sendable {
        case absent, stale, wrongRecipient, missingEnvelopeProof, existingAccountCall
    }

    @Test(arguments: AccountCallOfferCase.allCases)
    func accountCallOfferCannotOverrideTheConfirmedPersonOrAnExistingCall(_ option: AccountCallOfferCase) throws {
        let fixture = AccountCallFixture()
        defer { fixture.disconnect() }
        let sender = try fixture.peer("offer-author", account: "a")
        let receiver = try fixture.peer("offer-recipient", account: "b")
        let author = sender.viewModel, recipient = receiver.viewModel
        try fixture.introduce(receiver, to: sender)
        try fixture.introduce(sender, to: receiver)
        author.disconnect(); recipient.disconnect()
        let call = try prepareSharedAccountCall(author: author, recipients: [recipient])

        let earlier = try beginPeopleRegistration(from: author, to: recipient)
        let earlierURL = try confirmPeopleRegistration(earlier, from: author, to: recipient)
        let earlierReceipt = try ContactReplyURL.decode(earlierURL)
        let earlierHasOffer = earlierReceipt.contactAccountCallOffer != nil
        try #require(earlierHasOffer)
        let former = try #require(recipient.savedRemoteUsers.first)
        try #require(recipient.removeSavedUser(former.id))

        let current = try beginPeopleRegistration(from: author, to: recipient)
        let reply = try recipient.contactReplyURLForSharing(current, expectedAccountAccessID: recipient.accountAccessID)
        try author.receiveContactReplyURL(reply)
        let currentURL = try author.contactReplyURLForSharing(current, expectedAccountAccessID: author.accountAccessID)
        let retryURL = try author.contactReplyURLForSharing(current, expectedAccountAccessID: author.accountAccessID)
        var confirmation = try ContactReplyURL.decode(currentURL)
        let stableOffer = try confirmation.contactAccountCallOffer != nil
            && confirmation.contactAccountCallOffer == ContactReplyURL.decode(retryURL).contactAccountCallOffer
        #expect(stableOffer)
        let before = try accountCallBeforeConfirmation(
            for: option, call: call, recipient: recipient, earlier: earlierReceipt, confirmation: &confirmation)
        try recipient.receiveContactReplyURL(ContactReplyURL.make(confirmation))
        let presentPerson = recipient.savedRemoteUsers.first
        let baseWasAccepted = presentPerson != nil && presentPerson?.id != former.id
        let currentCredential = try recipient.groupRepository.credential(for: call)
        let keptExistingState = currentCredential == before
        #expect(baseWasAccepted && keptExistingState)
    }

    private func accountCallBeforeConfirmation(
        for option: AccountCallOfferCase, call: UUID, recipient: IntercomViewModel,
        earlier: DirectInvitationReceipt, confirmation: inout DirectInvitationReceipt
    ) throws -> GroupAccessCredential? {
        switch option {
        case .absent:
            confirmation.contactAccountCallOffer = nil
        case .stale:
            confirmation.contactAccountCallOffer = earlier.contactAccountCallOffer
        case .wrongRecipient:
            confirmation.contactAccountCallOffer?.recipientMemberID = "different-device"
        case .missingEnvelopeProof:
            confirmation.contactAccountCallOffer?.proof = nil
        case .existingAccountCall:
            let person = try #require(recipient.savedRemoteUsers.first)
            try #require(recipient.selectUser(person.id, connectIfIdle: false))
        }
        return try recipient.groupRepository.credential(for: call)
    }

    private func prepareSharedAccountCall(
        author: IntercomViewModel, recipients: [IntercomViewModel]
    ) throws -> UUID {
        let person = try #require(author.savedRemoteUsers.first)
        let knownDevices = person.memberIDs.count == recipients.count
        try #require(knownDevices)
        try #require(author.selectUser(person.id, connectIfIdle: false))
        let callID = try #require(author.selectedGroup?.id)
        let link = try #require(author.makeGroupInviteURL(for: callID))
        for recipient in recipients {
            try recipient.acceptInviteURL(link, connectIfIdle: false)
            let sharesRoute = try accountCallRouteMatches(callID, on: author, and: recipient)
            try #require(sharesRoute)
        }
        return callID
    }

    private func accountCallRouteMatches(
        _ id: UUID, on author: IntercomViewModel, and recipient: IntercomViewModel
    ) throws -> Bool {
        guard let first = try author.groupRepository.credential(for: id),
              let second = try recipient.groupRepository.credential(for: id) else { return false }
        return RTCCredential.derived(groupID: id.uuidString, secret: first.secret).groupHash
            == RTCCredential.derived(groupID: id.uuidString, secret: second.secret).groupHash
    }
}
