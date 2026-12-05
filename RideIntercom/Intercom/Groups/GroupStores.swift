import Foundation

struct LocalMemberIdentity: Equatable {
    let memberID: String
    var displayName: String
    /// False until the person saves a name; the default "You" is not a choice.
    var hasChosenName = false
}

protocol LocalMemberIdentityStoring: AnyObject {
    func loadOrCreate() -> LocalMemberIdentity
    func saveDisplayName(_ displayName: String)
}

final class UserDefaultsLocalMemberIdentityStore: LocalMemberIdentityStoring {
    private let defaults: UserDefaults
    private let makeID: () -> String
    private let defaultDisplayName: () -> String
    private let memberIDKey = "RideIntercom.localMemberID"
    private let displayNameKey = "RideIntercom.localDisplayName"
    private let nameChosenKey = "RideIntercom.localDisplayNameChosen"

    init(
        defaults: UserDefaults = .standard,
        makeID: @escaping () -> String = { "member-\(UUID().uuidString.prefix(8).lowercased())" },
        defaultDisplayName: @escaping () -> String = { "You" }
    ) {
        self.defaults = defaults
        self.makeID = makeID
        self.defaultDisplayName = defaultDisplayName
    }

    func saveDisplayName(_ displayName: String) {
        defaults.set(displayName, forKey: displayNameKey)
        defaults.set(true, forKey: nameChosenKey)
    }

    func loadExisting() -> LocalMemberIdentity? {
        guard let memberID = defaults.string(forKey: memberIDKey),
              let displayName = defaults.string(forKey: displayNameKey) else { return nil }
        // Names saved before the flag existed differ from the default.
        let chosen = defaults.bool(forKey: nameChosenKey) || displayName != defaultDisplayName()
        return LocalMemberIdentity(memberID: memberID, displayName: displayName, hasChosenName: chosen)
    }

    func loadOrCreate() -> LocalMemberIdentity {
        if let identity = loadExisting() { return identity }
        let identity = LocalMemberIdentity(
            memberID: defaults.string(forKey: memberIDKey) ?? makeID(),
            displayName: defaults.string(forKey: displayNameKey) ?? defaultDisplayName()
        )
        defaults.set(identity.memberID, forKey: memberIDKey)
        defaults.set(identity.displayName, forKey: displayNameKey)
        return identity
    }
}

protocol KeychainSecretStoring: AnyObject {
    func accounts(service: String) throws -> [String]
    func saveSecret(_ secret: String, service: String, account: String) throws
    func createSecretIfAbsent(_ secret: String, service: String, account: String) throws -> String
    func secret(service: String, account: String) throws -> String?
    func deleteSecret(service: String, account: String) throws
}

enum KeychainSecretStoreError: Error, Equatable {
    case unexpectedStatus(Int32)
    case invalidData
}
