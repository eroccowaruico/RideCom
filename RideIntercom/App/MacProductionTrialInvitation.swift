#if os(macOS) && DEBUG
import AppKit
import CryptoKit
import Darwin
import Foundation

/// Creates the sender's fixture without running the application window or any call services.
@MainActor
enum MacProductionTrialInvitation {
    private static let option = "--ridecom-prepare-production-trial"
    private static let cleanupOption = "--ridecom-cleanup-production-trial"
    private static let outputName = "invitation.url"
    private static let pendingName = ".invitation.pending"
    private static let lifetime: TimeInterval = 10 * 60

    private enum Failure: String, Error {
        case accountUnavailable, memberUnavailable, identityUnavailable, existingGroup, outputUnavailable
        case outputPending
    }
    struct Sender {
        let member: LocalMemberIdentity
        let signer: DeviceIdentitySigner
    }

    #if !RIDEINTERCOM_VALIDATION
    static func runIfRequested() {
        let arguments = CommandLine.arguments
        if arguments.dropFirst().first == cleanupOption {
            guard arguments.count == 3, let id = UUID(uuidString: arguments[2]),
                  hasExclusiveApplicationAccess() else {
                print("ridecom.trialInvitation.cleanupRefused")
                exit(2)
            }
            do {
                try cleanup(id: id, cache: URL.cachesDirectory)
                print("ridecom.trialInvitation.cleaned")
                exit(0)
            } catch {
                print("ridecom.trialInvitation.cleanupRefused")
                exit(1)
            }
        }
        guard arguments.contains(option) else { return }
        var pipeMetadata = stat()
        guard arguments.count == 4, arguments[1] == option, let id = UUID(uuidString: arguments[2]),
              let descriptor = Int32(arguments[3]), descriptor >= 3, fstat(descriptor, &pipeMetadata) == 0,
              pipeMetadata.st_mode & S_IFMT == S_IFIFO, fcntl(descriptor, F_GETFL) & O_ACCMODE == O_WRONLY,
              hasExclusiveApplicationAccess() else {
            print("ridecom.trialInvitation.refused")
            exit(2)
        }
        guard fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) == 0 else {
            print("ridecom.trialInvitation.refused")
            exit(2)
        }
        do {
            signal(SIGPIPE, SIG_IGN)
            let destination = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try prepareAndExport(id: id, destination: destination)
            print("ridecom.trialInvitation.prepared")
            exit(0)
        } catch Failure.outputPending {
            print("ridecom.trialInvitation.outputPending")
            exit(1)
        } catch let error as Failure {
            print("ridecom.trialInvitation.refused " + error.rawValue)
            exit(1)
        } catch {
            print("ridecom.trialInvitation.refused storageOrSigning")
            exit(1)
        }
    }

    private static func hasExclusiveApplicationAccess() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains(where: { $0.processIdentifier != getpid() })
    }

    private static func prepareAndExport(id: UUID, destination: FileHandle) throws {
        let account = AppleAccountSession.makeForCurrentProcess()
        guard !account.storageUnavailable, !account.deletion.blocksSignIn, let userID = account.userID else {
            throw Failure.accountUnavailable
        }
        let base = Bundle.main.object(forInfoDictionaryKey: "StorageNamespace") as? String ?? "RideIntercom"
        let namespace = AppleAccountSession.storageNamespace(base: base, userID: userID)
        guard let defaults = UserDefaults(suiteName: namespace) else { throw Failure.accountUnavailable }
        let settings = InternetConnectionSettingsStore(
            namespace: namespace, fixedWorkerOrigin: InternetConnectionSettingsStore.productionOrigin)
        guard let member = UserDefaultsLocalMemberIdentityStore(defaults: defaults).loadExisting() else {
            throw Failure.memberUnavailable
        }
        guard let identity = try? settings.loadIdentity(memberID: member.memberID),
              identity.issuer == InternetConnectionSettingsStore.productionOrigin.absoluteString else {
            throw Failure.identityUnavailable
        }
        let savedSigner = try? settings.invitationSigner(
            memberID: member.memberID, expectedPublicKey: identity.deviceKey)
        guard let signer = savedSigner,
              signer.identity?.envelope == identity.envelope else { throw Failure.identityUnavailable }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let groups = support.appendingPathComponent(namespace, isDirectory: true)
            .appendingPathComponent("Groups", isDirectory: true)
        let repository = GroupRepository(store: FileGroupStore(directory: groups),
                                         credentials: KeychainGroupCredentialStore(namespace: namespace))
        let authority = DirectInvitationAuthority(keychain: SystemKeychainSecretStore(), namespace: namespace)
        let directory = outputDirectory(for: id, cache: URL.cachesDirectory)
        guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else { throw Failure.outputUnavailable }
        if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(outputName).path) {
            try prepare(id: id, directory: directory, sender: .init(member: member, signer: signer),
                        authority: authority, repository: repository)
        }
        try export(id: id, directory: directory, signer: signer, repository: repository, destination: destination)
    }
    #endif

    private static func outputDirectory(for id: UUID, cache: URL) -> URL {
        cache.appendingPathComponent("RideComTrialInvitation-" + id.uuidString, isDirectory: true)
    }

    /// Removes only the files belonging to this trial. The protected cache is owned by the App.
    static func cleanup(id: UUID, cache: URL) throws {
        let directory = outputDirectory(for: id, cache: cache)
        var metadata = stat()
        if lstat(directory.path, &metadata) == -1, errno == ENOENT { return }
        let folder = try lockOutputDirectory(directory)
        defer { close(folder) }
        for name in [outputName, pendingName] {
            if fstatat(folder, name, &metadata, AT_SYMLINK_NOFOLLOW) == -1 {
                if errno == ENOENT { continue }
                throw Failure.outputUnavailable
            }
            guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_uid == geteuid(),
                  metadata.st_mode & 0o777 == 0o600, unlinkat(folder, name, 0) == 0 else {
                throw Failure.outputUnavailable
            }
        }
        guard rmdir(directory.path) == 0 else { throw Failure.outputUnavailable }
    }

    static func export(
        id: UUID, directory: URL, signer: DeviceIdentitySigner, repository: GroupRepository, destination: FileHandle
    ) throws {
        let folder = try lockOutputDirectory(directory)
        defer { close(folder) }
        let bytes = try readInviteFile(in: folder, name: outputName)
        let token = try decode(bytes)
        _ = try repository.load(localMemberID: signer.memberID)
        guard let snapshot = repository.writableSnapshot else { throw Failure.existingGroup }
        try repository.withCurrentSnapshot(snapshot) {
            try validate(token, id: id, signer: signer, repository: repository, snapshot: snapshot)
            try destination.write(contentsOf: bytes)
        }
    }

    static func prepare(
        id: UUID, directory: URL, sender: Sender,
        authority: DirectInvitationAuthority, repository: GroupRepository,
        now: TimeInterval = Date().timeIntervalSince1970,
        publish: (Int32) -> Bool = { linkat($0, ".invitation.pending", $0, "invitation.url", 0) == 0 }
    ) throws {
        let folder = try lockOutputDirectory(directory)
        defer { close(folder) }
        let member = sender.member
        let signer = sender.signer

        var metadata = stat()
        guard fstatat(folder, outputName, &metadata, AT_SYMLINK_NOFOLLOW) == -1, errno == ENOENT else {
            throw Failure.outputUnavailable
        }
        let groups = try repository.load(localMemberID: member.memberID)
        if groups.contains(where: { $0.id == id }) {
            try publishPending(in: folder, id: id, signer: signer, repository: repository, publish: publish)
            return
        }
        let output = openat(folder, pendingName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw Failure.outputUnavailable }
        let file = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        var keepPending = false
        defer { if !keepPending { unlinkat(folder, pendingName, 0) } }
        guard fchmod(output, 0o600) == 0, hasNoExtendedACL(output) else { throw Failure.outputUnavailable }
        let binding = signer.principal.map { [member.memberID: AccountDeviceBinding(principal: $0,
                                                                                   publicKey: signer.publicKey)] }
        let group = try IntercomGroup(id: id, name: "RideCom Trial " + id.uuidString.prefix(8),
                                     members: [.init(id: member.memberID, displayName: member.displayName)],
                                     accountDevices: binding ?? [:])
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
        let credential = GroupAccessCredential(groupID: id, secret: secret)
        let token = try GroupInviteToken.make(authority: authority, signer: signer, credential: credential,
                                            groupName: group.name, inviterMemberID: member.memberID,
                                            inviterDisplayName: member.displayName, issuedAt: now,
                                            expiresAt: now + lifetime)
        guard let invitation = token.directInvitation?.context else { throw Failure.identityUnavailable }
        let url = try GroupInviteTokenCodec.joinURL(for: token)
        try file.write(contentsOf: Data(url.absoluteString.utf8))
        try file.synchronize()
        try file.close()

        // Publish the link only after the group and its invitation record are both durable.
        // A failing store write may already have committed, so keep the staged link for validation on retry.
        keepPending = true
        try repository.update([group] + groups, credential: credential, now: now,
                              issuedOrdinaryInvitation: invitation)
        try publishPending(in: folder, id: id, signer: signer, repository: repository, publish: publish)
    }

    private static func publishPending(
        in folder: Int32, id: UUID, signer: DeviceIdentitySigner, repository: GroupRepository,
        publish: (Int32) -> Bool
    ) throws {
        let token = try decode(readInviteFile(in: folder, name: pendingName))
        guard let snapshot = repository.writableSnapshot else { throw Failure.existingGroup }
        try repository.withCurrentSnapshot(snapshot) {
            try validate(token, id: id, signer: signer, repository: repository, snapshot: snapshot)
            guard publish(folder) else { throw Failure.outputPending }
        }
        unlinkat(folder, pendingName, 0)
    }

    private static func lockOutputDirectory(_ directory: URL) throws -> Int32 {
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw Failure.outputUnavailable }
        var metadata = stat()
        guard fstat(folder, &metadata) == 0, metadata.st_uid == geteuid(), metadata.st_mode & 0o777 == 0o700,
              hasNoExtendedACL(folder), flock(folder, LOCK_EX | LOCK_NB) == 0 else {
            close(folder)
            throw Failure.outputUnavailable
        }
        return folder
    }

    private static func readInviteFile(in folder: Int32, name: String) throws -> Data {
        let descriptor = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.existingGroup }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_uid == geteuid(), metadata.st_mode & 0o777 == 0o600,
              hasNoExtendedACL(descriptor), (1...8192).contains(metadata.st_size),
              let bytes = try file.read(upToCount: 8193), bytes.count <= 8192 else {
            throw Failure.outputUnavailable
        }
        return bytes
    }

    private static func decode(_ bytes: Data) throws -> GroupInviteToken {
        guard let value = String(data: bytes, encoding: .utf8), let url = URL(string: value) else {
            throw Failure.outputUnavailable
        }
        return try GroupInviteTokenCodec.decodeJoinURL(url)
    }

    private static func validate(
        _ token: GroupInviteToken, id: UUID, signer: DeviceIdentitySigner,
        repository: GroupRepository, snapshot: GroupSnapshot
    ) throws {
        let now = Date().timeIntervalSince1970
        guard token.groupID == id, token.groupName == "RideCom Trial " + id.uuidString.prefix(8),
              token.inviterMemberID == signer.memberID, token.identityProof?.publicKey == signer.publicKey,
              !token.isExpired(now: now), let invitation = token.directInvitation?.context,
              repository.issuedOrdinaryGroupInvitations(now: now).contains(invitation),
              let reference = snapshot.groups.first(where: { $0.id == id })?.credentialReference,
              try repository.credentialSecret(reference: reference) == token.groupSecret else {
            throw Failure.existingGroup
        }
    }

    private static func hasNoExtendedACL(_ descriptor: Int32) -> Bool {
        if let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(acl))
            return false
        }
        return errno == ENOENT
    }
}
#endif
