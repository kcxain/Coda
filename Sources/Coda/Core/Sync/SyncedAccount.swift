import Foundation

/// A saved platform login as it sits in the sync folder. The folder lives in
/// the user's own iCloud Drive, which only their Apple Account can read, so
/// the credentials travel with the rest of sync without a separate passphrase.
struct SyncedAccount: SyncedItem {
    let provider: MusicProvider
    let userID: String
    var nickname: String
    var avatarURL: String?
    var credentials: [String: String]

    var id: String { "\(provider.rawValue):\(userID)" }
    var contentDigest: String { Self.digest(of: Self.normalizedCredentials(of: account)) }
    func yields(to remote: SyncedAccount) -> Bool { true }

    var account: MusicAccount {
        MusicAccount(id: id, provider: provider, userID: userID, nickname: nickname, credentials: credentials, avatarURL: avatarURL)
    }

    /// Well-formed without asking the platform.
    var isValid: Bool {
        !userID.isEmpty && userID != "0" && !credentials.isEmpty
            && Self.normalizedCredentials(of: account).platformUserID == userID
    }

    private static func normalizedCredentials(of account: MusicAccount) -> [String: String] {
        var credentials = account.credentials
        if credentials.platformUserID.isEmpty, !account.userID.isEmpty, !credentials.isEmpty {
            credentials["userid"] = account.userID
        }
        return credentials
    }
}

extension SyncSource where Value == SyncedAccount {
    /// The accounts saved on this device, for every platform.
    static func accounts(_ manager: @escaping @MainActor () -> MusicAccountManager) -> Self {
        Self(items: { manager().syncedAccounts },
             apply: { id, value, _ in
                 guard id == value.id, value.isValid else { return .rejected }
                 return try manager().applySynced(value)
             },
             remove: { try await manager().removeSynced($0) },
             finish: { manager().finishSyncedChanges() })
    }
}
