import Foundation

/// Serializes backup requests for one signed-in app session and one iCloud account.
@MainActor
final class CallRelationshipBackupSync {
    enum Status: Equatable {
        case idle
        case pending
        case saved
        case retryPending
        case requiresReconciliation
    }

    private let repository: GroupRepository
    private let store: CloudKitCallRelationshipBackupStore
    private let checkpoints: CallRelationshipBackupCheckpointStore
    private let activeSigner: () throws -> DeviceIdentitySigner?
    private let applyRemovals: (Set<String>, DeviceIdentitySigner) throws -> Bool
    private var pending = false
    private var refreshRequested = false
    private(set) var task: Task<Void, Never>?
    private(set) var status: Status = .idle

    init(
        repository: GroupRepository, store: CloudKitCallRelationshipBackupStore,
        checkpoints: CallRelationshipBackupCheckpointStore,
        applyRemovals: @escaping (Set<String>, DeviceIdentitySigner) throws -> Bool = { _, _ in false },
        activeSigner: @escaping () throws -> DeviceIdentitySigner?
    ) {
        self.repository = repository
        self.store = store
        self.checkpoints = checkpoints
        self.activeSigner = activeSigner
        self.applyRemovals = applyRemovals
    }

    func contactRemovalScope(for owner: AccountPrincipal) throws -> String {
        try checkpoints.contactRemovalScope(for: owner)
    }

    func request(checkForRemovals: Bool = false) {
        pending = true
        refreshRequested = refreshRequested || checkForRemovals
        status = .pending
        guard task == nil else { return }
        task = Task { [weak self] in await self?.drainRequests() }
    }

    func stop() {
        pending = false
        refreshRequested = false
        task?.cancel()
        status = .idle
    }

    private func drainRequests() async {
        defer { task = nil }
        while pending && !Task.isCancelled {
            pending = false
            let refresh = refreshRequested
            refreshRequested = false
            do {
                try await saveCurrentSnapshot(checkForRemovals: refresh)
            } catch {
                if !Task.isCancelled { status = .retryPending }
            }
        }
    }

    private func saveCurrentSnapshot(checkForRemovals: Bool) async throws {
        guard let signer = try activeSigner(), let owner = signer.principal else { status = .idle; return }
        let now = Date().timeIntervalSince1970
        let local = try repository.callRelationshipBackup(as: signer, now: now)
        let checkpoint = try checkpoints.load(as: signer)
        let localFingerprint = try CallRelationshipBackupCheckpointStore.fingerprint(local)
        let scope = try contactRemovalScope(for: owner)
        let queued = Set((repository.writableSnapshot?.cloudContactRemovals ?? [])
            .filter { $0.scope == scope }.map(\.contactGeneration))
        if !checkForRemovals, queued.isEmpty, checkpoint?.saved == localFingerprint && checkpoint?.pending == nil {
            status = .saved
            return
        }
        if queued.isEmpty, local.isEmpty, checkpoint == nil || repository.writableSnapshot?.backupRemovals == nil {
            status = checkpoint == nil ? .idle : .requiresReconciliation
            return
        }

        let remote = try await store.load(as: signer, now: now)
        if pending { refreshRequested = refreshRequested || checkForRemovals; return }
        guard let current = try signerMatching(signer),
              try await applyRemoteContactRemovals(remote, as: current) else { return }
        try await saveCandidate(afterPublishing: queued, to: remote, checkpoint: checkpoint, as: current)
    }

    /// Return false if the local snapshot or session has to be read again.
    private func applyRemoteContactRemovals(_ remote: CloudKitCallRelationshipBackupStore.Saved?,
                                            as signer: DeviceIdentitySigner) async throws -> Bool {
        guard let known = remote?.backup.contactRemovals, !known.isEmpty else { return true }
        try await store.verifyAccess()
        if pending { refreshRequested = true; return false }
        guard let current = try signerMatching(signer) else { return false }
        guard try applyRemovals(known, current) else { return true }
        request(checkForRemovals: true)
        return false
    }

    private func saveCandidate(afterPublishing queued: Set<String>,
                               to remote: CloudKitCallRelationshipBackupStore.Saved?,
                               checkpoint: CallRelationshipBackupCheckpointStore.Checkpoint?,
                               as signer: DeviceIdentitySigner) async throws {
        if queued.isEmpty {
            try await saveCandidate(to: remote, checkpoint: checkpoint, as: signer)
            return
        }
        guard let remote else { status = .requiresReconciliation; return }
        let published = queued.isSubset(of: remote.backup.contactRemovals) ? remote :
            try await store.saveContactRemovals(queued, from: remote, as: signer, now: Date().timeIntervalSince1970)
        guard !pending, let current = try signerMatching(signer) else { return }
        try await saveCandidate(to: published, checkpoint: checkpoint, as: current)
    }

    private func saveCandidate(to remote: CloudKitCallRelationshipBackupStore.Saved?,
                               checkpoint: CallRelationshipBackupCheckpointStore.Checkpoint?,
                               as current: DeviceIdentitySigner) async throws {
        let commitTime = Date().timeIntervalSince1970
        let candidate = try repository.callRelationshipBackup(as: current, now: commitTime)
        let removals = repository.writableSnapshot?.backupRemovals
        guard !candidate.isEmpty || (checkpoint != nil && removals != nil)
                || remote?.backup.contactRemovals.isEmpty == false else {
            status = checkpoint == nil ? .idle : .requiresReconciliation
            return
        }
        let candidateFingerprint = try CallRelationshipBackupCheckpointStore.fingerprint(candidate)
        let remoteCandidate = remote?.backup.withoutContactRemovals()
        let remoteFingerprint = try remoteCandidate.map(CallRelationshipBackupCheckpointStore.fingerprint)
        if remoteFingerprint == candidateFingerprint {
            try checkpoints.save(.init(saved: candidateFingerprint, pending: nil), as: current)
            status = .saved
            return
        }
        guard checkpoint?.matches(remoteFingerprint) ?? (remoteFingerprint == nil) else {
            try await applyContactRemovals(removals, to: remote, keeping: candidate, after: checkpoint?.saved,
                                           as: current)
            return
        }
        if candidate.isEmpty,
           try remoteCandidate.flatMap({ try removals?.permitsClearing($0, to: candidate) }) != true {
            status = .requiresReconciliation
            return
        }

        try checkpoints.save(.init(saved: remoteFingerprint, pending: candidateFingerprint), as: current)
        _ = try await store.save(candidate, replacing: remote, as: current, now: commitTime,
                                 clearing: candidate.isEmpty ? removals : nil)
        guard try signerMatching(current) != nil else { return }
        try checkpoints.save(.init(saved: candidateFingerprint, pending: nil), as: current)
        if !pending { status = .saved }
    }

    private func applyContactRemovals(_ removals: CallRelationshipBackupRemovals?,
                                      to remote: CloudKitCallRelationshipBackupStore.Saved?,
                                      keeping local: CallRelationshipBackup, after lastSaved: String?,
                                      as signer: DeviceIdentitySigner) async throws {
        guard !pending, !Task.isCancelled else { return }
        status = .requiresReconciliation
        guard let remote, let lastSaved, let removals else { return }
        let ids = try removals.removableContacts(in: remote.backup, absentFrom: local, after: lastSaved)
        guard !ids.isEmpty else { return }
        let updated = try await store.removeContacts(ids, from: remote, as: signer, now: Date().timeIntervalSince1970)
        // Keep the old checkpoint while other cloud changes have yet to reach this device.
        guard try signerMatching(signer) != nil, updated.backup.withoutContactRemovals() == local else { return }
        let fingerprint = try CallRelationshipBackupCheckpointStore.fingerprint(local)
        try checkpoints.save(.init(saved: fingerprint, pending: nil), as: signer)
        if !pending { status = .saved }
    }

    private func signerMatching(_ previous: DeviceIdentitySigner) throws -> DeviceIdentitySigner? {
        guard !Task.isCancelled else { return nil }
        guard let signer = try activeSigner(), signer.principal == previous.principal,
              signer.memberID == previous.memberID, signer.publicKey == previous.publicKey
        else { status = .idle; return nil }
        return signer
    }
}
