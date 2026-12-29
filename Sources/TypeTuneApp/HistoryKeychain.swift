// Keychain storage of the typing history key, adapted from KeyType's KeychainPassphrase
// (21df2cc1, MIT, Copyright (c) 2026 Xi Nai Lai). See ThirdPartyNotices.
// Changed: a raw 256-bit CryptoKit key instead of a hex passphrase; kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
// a key added meanwhile by another call is read back instead of failing.
import CryptoKit
import Decisions
import Foundation
import Security

/// T5.1: the key of `TypingHistory.sealed` (decision 52), a generic password item of this app. Used only for the
/// owner's storage (`PersonalStorage.owner`): under `TYPETUNE_SANDBOX` `HistoryRecorder` keeps the key in memory and
/// never calls this enum. Not called by the checks: they never touch the owner's keychain.
///
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` is asked for, but SecItem.h says `kSecAttrAccessible` is "currently
/// not supported for macOS keychain items" unless the item is synchronizable, which ThisDeviceOnly values exclude. In
/// the file-based login keychain used here it is likely ignored: the item is not synced (the login keychain is local)
/// and is readable while the keychain is unlocked. Honouring it needs `kSecUseDataProtectionKeychain`, which may need
/// an entitlement the local signing certificate cannot carry; not tried.
enum HistoryKeychain {
    static let service = "dev.typetune.workbench.history"
    static let account = "TypingHistory.sealed"

    enum Failure: Error, CustomStringConvertible {
        case unexpectedStatus(OSStatus)
        case malformedItem

        var description: String {
            switch self {
            case .unexpectedStatus(let status): return "Keychain error (OSStatus \(status))"
            case .malformedItem: return "Keychain item is not a 256-bit key"
            }
        }
    }

    /// The stored key, or a new one stored on first use.
    static func loadOrCreate(service: String) throws -> SymmetricKey {
        if let key = try load(service: service) { return key }
        return try create(service: service)
    }

    /// nil when there is no key yet.
    static func load(service: String) throws -> SymmetricKey? {
        var query = baseQuery(service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, data.count == 32 else { throw Failure.malformedItem }
            return SymmetricKey(data: data)
        case errSecItemNotFound:
            return nil
        default:
            throw Failure.unexpectedStatus(status)
        }
    }

    /// A new random key. If a key was stored meanwhile, that one is returned: two keys must never seal one file.
    static func create(service: String) throws -> SymmetricKey {
        let key = SymmetricKey(size: .bits256)
        var attributes = baseQuery(service)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let status = SecItemAdd(attributes as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return key
        case errSecDuplicateItem:
            guard let stored = try load(service: service) else { throw Failure.unexpectedStatus(status) }
            return stored
        default:
            throw Failure.unexpectedStatus(status)
        }
    }

    /// Safe when nothing is stored.
    static func delete(service: String) throws {
        let status = SecItemDelete(baseQuery(service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unexpectedStatus(status) }
    }

    /// «Очистить историю»: the file, then the key. Without the key no copy of the file (a backup, a disk block not yet
    /// reused) can be read.
    static func clearHistory(file: SealedHistoryFile, service: String) throws {
        try file.erase()
        try delete(service: service)
    }

    private static func baseQuery(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
