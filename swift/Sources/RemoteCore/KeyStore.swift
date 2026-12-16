import Foundation

import Security

/// Stores a Noise static private key.
public protocol KeyStore {
    /// Returns the key, creating and storing one on first use.
    func loadOrCreate() throws -> NoiseKeyPair
}

public enum KeyStoreError: Error, Equatable {
    case keychain(Int32)
    case corrupt
}

/// Keychain item, this device only, never synced to iCloud Keychain (ADR-004).
///
/// macOS: generic password in the login keychain, readable after first unlock.
/// iOS: `requireUserPresence` puts Face ID, Touch ID or the passcode in front of every read.
public final class KeychainKeyStore: KeyStore {
    private let service: String
    private let account: String
    private let requireUserPresence: Bool

    public init(service: String = "sk.barlog.remote", account: String, requireUserPresence: Bool = false) {
        self.service = service
        self.account = account
        self.requireUserPresence = requireUserPresence
    }

    public func loadOrCreate() throws -> NoiseKeyPair {
        if let existing = try read() { return try NoiseKeyPair(privateKeyBytes: existing) }
        let fresh = NoiseKeyPair()
        try write(fresh.privateKey.rawRepresentation)
        return fresh
    }

    /// Deletes the key. The next `loadOrCreate` makes a new identity, which needs pairing again.
    public func delete() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeyStoreError.keychain(status) }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    private func read() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
        guard let data = result as? Data, data.count == 32 else { throw KeyStoreError.corrupt }
        return data
    }

    private func write(_ key: Data) throws {
        var item = baseQuery()
        item[kSecValueData as String] = key
        if requireUserPresence {
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, &error)
            else { throw KeyStoreError.keychain(errSecParam) }
            item[kSecAttrAccessControl as String] = access
        } else {
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
    }
}

/// Private key in a file readable only by the owner. For the CLI test client and tests.
public final class FileKeyStore: KeyStore {
    private let url: URL
    public init(url: URL) { self.url = url }

    public func loadOrCreate() throws -> NoiseKeyPair {
        if let data = FileManager.default.contents(atPath: url.path) {
            guard data.count == 32 else { throw KeyStoreError.corrupt }
            return try NoiseKeyPair(privateKeyBytes: data)
        }
        let fresh = NoiseKeyPair()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(
            atPath: url.path, contents: fresh.privateKey.rawRepresentation, attributes: [.posixPermissions: 0o600])
        else { throw KeyStoreError.corrupt }
        return fresh
    }
}

/// One generic-password Keychain item holding arbitrary bytes, this device only, never synced.
public struct KeychainItem {
    public let service: String
    public let account: String

    public init(service: String = "sk.barlog.remote", account: String) {
        self.service = service
        self.account = account
    }

    public func read() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
        return result as? Data
    }

    /// Replaces the item.
    public func write(_ data: Data) throws {
        try delete()
        var item = baseQuery()
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeyStoreError.keychain(status) }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }
}
