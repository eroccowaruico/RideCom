#if os(macOS) && DEBUG
import Foundation
import Testing
@testable import RideIntercom

@MainActor
struct MacProductionTrialInvitationTests {
    @Test func publishesShortLivedInvitationWithItsSavedGroupAndRejectsReuse() throws {
        let fixture = try GroupStorageFixture()
        defer { fixture.remove() }
        let output = try outputDirectory(in: fixture)
        let secondOutput = try outputDirectory(in: fixture)
        let now = Date().timeIntervalSince1970.rounded(.down)
        let id = UUID()
        let authority = testInvitationAuthority()

        try prepare(id, in: output, fixture: fixture, authority: authority, now: now)
        let file = output.appendingPathComponent("invitation.url")
        let contents = try String(contentsOf: file, encoding: .utf8)
        let token = try GroupInviteTokenCodec.decodeJoinURL(#require(URL(string: contents)))
        #expect(token.groupID == id)
        #expect(token.groupName == "RideCom Trial " + id.uuidString.prefix(8))
        #expect(token.expiresAt == now + 600)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let reloaded = fixture.restart()
        #expect(try reloaded.load(localMemberID: "local").map(\.id) == [id])
        #expect(try reloaded.credential(for: id)?.secret == token.groupSecret)
        #expect(reloaded.issuedOrdinaryGroupInvitations(now: now) == [try #require(token.directInvitation?.context)])
        #expect(reloaded.groupDeliveries.isEmpty)
        let destination = Pipe()
        try MacProductionTrialInvitation.export(id: id, directory: output, signer: testIdentitySigner("local"),
            repository: reloaded, destination: destination.fileHandleForWriting)
        try destination.fileHandleForWriting.close()
        #expect(destination.fileHandleForReading.readDataToEndOfFile() == Data(contents.utf8))

        #expect(throws: (any Error).self) {
            try prepare(id, in: secondOutput, fixture: fixture, authority: authority, now: now)
        }
        #expect(!FileManager.default.fileExists(atPath: secondOutput.appendingPathComponent("invitation.url").path))
        #expect(try String(contentsOf: file, encoding: .utf8) == contents)
    }

    @Test func unavailableStorageDoesNotPublishInvitation() throws {
        let fixture = try GroupStorageFixture()
        defer { fixture.remove() }
        let output = try outputDirectory(in: fixture)
        fixture.store.failCommit = true
        #expect(throws: (any Error).self) {
            try prepare(UUID(), in: output, fixture: fixture, authority: testInvitationAuthority(),
                        now: Date().timeIntervalSince1970)
        }
        #expect(!FileManager.default.fileExists(atPath: output.appendingPathComponent("invitation.url").path))
        #expect(try fixture.restart().load(localMemberID: "local").isEmpty)
    }

    @Test func retriesPublishingTheSameInvitationAfterACommittedGroup() throws {
        let fixture = try GroupStorageFixture()
        defer { fixture.remove() }
        let output = try outputDirectory(in: fixture)
        let now = Date().timeIntervalSince1970.rounded(.down)
        let id = UUID()
        let member = LocalMemberIdentity(memberID: "local", displayName: "Fixture")
        let signer = testIdentitySigner("local")
        let sender = MacProductionTrialInvitation.Sender(member: member, signer: signer)
        let authority = testInvitationAuthority()
        #expect(throws: (any Error).self) {
            try MacProductionTrialInvitation.prepare(id: id, directory: output, sender: sender,
                authority: authority, repository: fixture.repository, now: now, publish: { _ in false })
        }
        let pending = output.appendingPathComponent(".invitation.pending")
        let published = output.appendingPathComponent("invitation.url")
        let contents = try Data(contentsOf: pending)
        #expect(!FileManager.default.fileExists(atPath: published.path))
        let reloaded = fixture.restart()
        let reference = try #require(fixture.repository.issuedOrdinaryGroupInvitations(now: now).first)

        try MacProductionTrialInvitation.prepare(id: id, directory: output, sender: sender,
            authority: authority, repository: reloaded, now: now)
        #expect(try Data(contentsOf: published) == contents)
        #expect(reloaded.issuedOrdinaryGroupInvitations(now: now) == [reference])
        #expect(!FileManager.default.fileExists(atPath: pending.path))
    }

    @Test func cleansPublishedAndInterruptedTrialFilesWithoutTouchingOtherTrials() throws {
        let fixture = try GroupStorageFixture()
        defer { fixture.remove() }
        let id = UUID()
        let otherID = UUID()
        let output = try outputDirectory(in: fixture, name: "RideComTrialInvitation-" + id.uuidString)
        let other = try outputDirectory(in: fixture, name: "RideComTrialInvitation-" + otherID.uuidString)
        let now = Date().timeIntervalSince1970
        try prepare(id, in: output, fixture: fixture, authority: testInvitationAuthority(), now: now)
        let pending = output.appendingPathComponent(".invitation.pending")
        #expect(FileManager.default.createFile(atPath: pending.path, contents: Data(),
                                               attributes: [.posixPermissions: 0o600]))

        try MacProductionTrialInvitation.cleanup(id: id, cache: fixture.directory)
        try MacProductionTrialInvitation.cleanup(id: id, cache: fixture.directory)

        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(try fixture.restart().load(localMemberID: "local").map(\.id) == [id])
    }

    @Test func refusesRedirectedOutputDirectory() throws {
        let fixture = try GroupStorageFixture()
        defer { fixture.remove() }
        let id = UUID()
        let target = try outputDirectory(in: fixture)
        let file = target.appendingPathComponent("invitation.url")
        #expect(FileManager.default.createFile(atPath: file.path, contents: Data(),
                                               attributes: [.posixPermissions: 0o600]))
        let redirect = fixture.directory.appendingPathComponent("RideComTrialInvitation-" + id.uuidString)
        try FileManager.default.createSymbolicLink(at: redirect, withDestinationURL: target)

        #expect(throws: (any Error).self) {
            try MacProductionTrialInvitation.cleanup(id: id, cache: fixture.directory)
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    private func outputDirectory(in fixture: GroupStorageFixture, name: String = UUID().uuidString) throws -> URL {
        let directory = fixture.directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    private func prepare(_ id: UUID, in directory: URL, fixture: GroupStorageFixture,
                         authority: DirectInvitationAuthority, now: TimeInterval) throws {
        let sender = MacProductionTrialInvitation.Sender(member: .init(memberID: "local", displayName: "Fixture"),
                                                         signer: testIdentitySigner("local"))
        try MacProductionTrialInvitation.prepare(id: id, directory: directory, sender: sender,
            authority: authority, repository: fixture.repository, now: now)
    }
}
#endif
