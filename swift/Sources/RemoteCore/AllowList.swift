import CryptoKit
import Foundation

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

/// An unused pairing secret, stored only as its SHA-256.
public struct PairingOffer: Codable, Equatable {
    public var digest: Data
    public var expiresAt: Date
}

/// Everything the allow list persists. Shared between processes: `remote-agent pair` adds offers that a running
/// agent then accepts.
public struct AllowListState: Codable, Equatable {
    public var phones: [PairedPhone] = []
    public var offers: [PairingOffer] = []

    public init(phones: [PairedPhone] = [], offers: [PairingOffer] = []) {
        self.phones = phones
        self.offers = offers
    }
}

/// Persists the allow list. The agent uses a file, tests use memory.
public protocol AllowListStore {
    func load() throws -> AllowListState
    func save(_ state: AllowListState) throws
    /// Runs `body` while no other process changes the stored state. The default has no cross-process exclusion.
    func exclusive<T>(_ body: () throws -> T) throws -> T
}

extension AllowListStore {
    public func exclusive<T>(_ body: () throws -> T) throws -> T { try body() }
}

public final class MemoryAllowListStore: AllowListStore {
    private var state = AllowListState()
    public init() {}
    public func load() throws -> AllowListState { state }
    public func save(_ state: AllowListState) throws { self.state = state }
}

/// JSON file readable only by the owner. Files from before offers were stored (a bare array of phones) still load.
public final class FileAllowListStore: AllowListStore {
    private let url: URL
    public init(url: URL) { self.url = url }

    /// Holds an `flock` on `<file>.lock`, so `pair`, `revoke` and the running agent do not overwrite each other.
    public func exclusive<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw CocoaError(.fileLocking) }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    public func load() throws -> AllowListState {
        guard let data = FileManager.default.contents(atPath: url.path) else { return AllowListState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let state = try? decoder.decode(AllowListState.self, from: data) { return state }
        return AllowListState(phones: try decoder.decode([PairedPhone].self, from: data))
    }

    public func save(_ state: AllowListState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = url.appendingPathExtension("tmp")
        FileManager.default.createFile(atPath: temporary.path, contents: try encoder.encode(state), attributes: [.posixPermissions: 0o600])
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    }
}

/// The agent's list of phones that may open a session, and the one-time pairing offers that add to it.
///
/// A phone that is already listed needs no secret. An unknown phone must present an unexpired offer, which is used up
/// by the first phone that presents it. The state is reread before every decision, so `pair` and `revoke` from another
/// process apply to the next handshake. `onRevoke` lets the running session drop a phone at once.
public final class AllowList {
    public static let offerLifetime: TimeInterval = 300

    /// Called after a phone is removed.
    public var onRevoke: ((Data) -> Void)?

    private let store: AllowListStore
    private let now: () -> Date
    private let lock = NSLock()
    private var state: AllowListState

    public init(store: AllowListStore, now: @escaping () -> Date = Date.init) throws {
        self.store = store
        self.now = now
        state = try store.load()
    }

    /// The listed phones. Empty when the stored list cannot be read, so a damaged file never keeps a phone listed.
    public var list: [PairedPhone] {
        lock.lock(); defer { lock.unlock() }
        guard (try? reload()) != nil else { return [] }
        return state.phones
    }

    /// Creates a one-time secret for the QR code, valid for `offerLifetime` seconds. Only its hash is stored.
    public func makeOffer() throws -> Data {
        // The default generator is cryptographically secure on Apple platforms.
        let secret = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        lock.lock(); defer { lock.unlock() }
        try store.exclusive {
            try reload()
            pruneOffers()
            state.offers.append(PairingOffer(digest: Self.digest(secret), expiresAt: now().addingTimeInterval(AllowList.offerLifetime)))
            try store.save(state)
        }
        return secret
    }

    /// The `PhoneAuthorizer` for `SecureChannel`. It refuses when the list cannot be read or a pairing cannot be saved,
    /// because a pairing that is not stored would leave its one-time offer usable by another phone.
    public func authorize(phoneKey: Data, payload: Data, label: String = "phone") -> Bool {
        lock.lock(); defer { lock.unlock() }
        let result = try? store.exclusive { () throws -> Bool in
            try reload()
            if state.phones.contains(where: { $0.publicKey == phoneKey }) { return true }
            pruneOffers()
            let digest = Self.digest(payload)
            guard !payload.isEmpty, let index = state.offers.firstIndex(where: { $0.digest == digest }) else { return false }
            state.offers.remove(at: index)
            state.phones.append(PairedPhone(publicKey: phoneKey, label: label, pairedAt: now()))
            try store.save(state)
            return true
        }
        return result ?? false
    }

    /// Removes a phone. Returns whether it was listed.
    @discardableResult
    public func revoke(publicKey: Data) throws -> Bool {
        lock.lock()
        let removed: Bool
        do {
            removed = try store.exclusive {
                try reload()
                guard state.phones.contains(where: { $0.publicKey == publicKey }) else { return false }
                state.phones.removeAll { $0.publicKey == publicKey }
                try store.save(state)
                return true
            }
        } catch { lock.unlock(); throw error }
        lock.unlock()
        if removed { onRevoke?(publicKey) }
        return removed
    }

    private func reload() throws {
        state = try store.load()
    }

    private func pruneOffers() {
        let cutoff = now()
        state.offers.removeAll { $0.expiresAt <= cutoff }
    }

    private static func digest(_ secret: Data) -> Data { Data(SHA256.hash(data: secret)) }
}
