import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// A paired phone, identified by its Noise static public key.
public struct PairedPhone: Codable, Equatable {
    public var publicKey: Data
    public var label: String
    public var pairedAt: Date

    public init(publicKey: Data, label: String, pairedAt: Date) {
        self.publicKey = publicKey
        self.label = label
        self.pairedAt = pairedAt
    }
}

/// Persists the allow list. The agent uses a file, tests use memory.
public protocol AllowListStore {
    func load() throws -> [PairedPhone]
    func save(_ phones: [PairedPhone]) throws
}

public final class MemoryAllowListStore: AllowListStore {
    private var phones: [PairedPhone] = []
    public init() {}
    public func load() throws -> [PairedPhone] { phones }
    public func save(_ phones: [PairedPhone]) throws { self.phones = phones }
}

/// JSON file readable only by the owner.
public final class FileAllowListStore: AllowListStore {
    private let url: URL
    public init(url: URL) { self.url = url }

    public func load() throws -> [PairedPhone] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([PairedPhone].self, from: Data(contentsOf: url))
    }

    public func save(_ phones: [PairedPhone]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = url.appendingPathExtension("tmp")
        FileManager.default.createFile(atPath: temporary.path, contents: try encoder.encode(phones), attributes: [.posixPermissions: 0o600])
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    }
}

/// The agent's list of phones that may open a session, and the one-time pairing offers that add to it.
///
/// A phone that is already listed needs no secret. An unknown phone must present an unexpired offer, which is used up
/// by the first phone that presents it. Removing a phone takes effect on its next handshake, and `onRevoke` lets the
/// running session drop it at once, independent of IoT policy caching.
public final class AllowList {
    public static let offerLifetime: TimeInterval = 300

    /// Called after a phone is removed.
    public var onRevoke: ((Data) -> Void)?

    private let store: AllowListStore
    private let now: () -> Date
    private let lock = NSLock()
    private var phones: [PairedPhone]
    private var offers: [Data: Date] = [:] // SHA-256 of the secret to its expiry

    public init(store: AllowListStore, now: @escaping () -> Date = Date.init) throws {
        self.store = store
        self.now = now
        phones = try store.load()
    }

    public var list: [PairedPhone] { lock.lock(); defer { lock.unlock() }; return phones }

    /// Creates a one-time secret for the QR code. It is valid for `offerLifetime` seconds.
    public func makeOffer() -> Data {
        // The default generator is cryptographically secure on Apple platforms and Linux.
        let secret = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        lock.lock(); defer { lock.unlock() }
        pruneOffers()
        offers[Self.digest(secret)] = now().addingTimeInterval(AllowList.offerLifetime)
        return secret
    }

    /// The `PhoneAuthorizer` for `SecureChannel`.
    /// Reloads the stored list first, so a `revoke` from another process applies to the next handshake.
    public func authorize(phoneKey: Data, payload: Data, label: String = "phone") -> Bool {
        let stored = try? store.load()
        lock.lock()
        if let stored { phones = stored }
        if phones.contains(where: { $0.publicKey == phoneKey }) { lock.unlock(); return true }
        pruneOffers()
        guard !payload.isEmpty, offers.removeValue(forKey: Self.digest(payload)) != nil else { lock.unlock(); return false }
        phones.append(PairedPhone(publicKey: phoneKey, label: label, pairedAt: now()))
        let snapshot = phones
        lock.unlock()
        // If saving fails the pairing still works until restart. The agent logs this at its call site.
        try? store.save(snapshot)
        return true
    }

    /// Removes a phone. Returns whether it was listed.
    @discardableResult
    public func revoke(publicKey: Data) throws -> Bool {
        lock.lock()
        guard phones.contains(where: { $0.publicKey == publicKey }) else { lock.unlock(); return false }
        phones.removeAll { $0.publicKey == publicKey }
        let snapshot = phones
        lock.unlock()
        try store.save(snapshot)
        onRevoke?(publicKey)
        return true
    }

    private func pruneOffers() {
        let cutoff = now()
        offers = offers.filter { $0.value > cutoff }
    }

    private static func digest(_ secret: Data) -> Data { Data(SHA256.hash(data: secret)) }
}
