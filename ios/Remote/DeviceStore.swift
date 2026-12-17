import Foundation
import Observation
import RemoteCore

/// A Mac this phone has paired with. The agent key is public. The token and a pending pairing secret are in the Keychain.
struct Device: Codable, Identifiable, Equatable {
    var deviceID: String
    var host: String
    var authorizer: String
    var agentKey: Data
    var pairingURL: URL?
    /// The session that opens next (the last one used).
    var sessionID: String
    /// Every session this phone knows on the Mac, one per folder in the Mac app. Contains `sessionID`.
    var sessions: [String]
    /// False until the first session completes the Noise handshake with the pairing secret.
    var paired: Bool

    var id: String { deviceID }

    init(deviceID: String, host: String, authorizer: String, agentKey: Data, pairingURL: URL?, sessionID: String, paired: Bool) {
        self.deviceID = deviceID
        self.host = host
        self.authorizer = authorizer
        self.agentKey = agentKey
        self.pairingURL = pairingURL
        self.sessionID = sessionID
        sessions = [sessionID]
        self.paired = paired
    }

    /// Devices saved before `sessions` existed have only `sessionID`.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try container.decode(String.self, forKey: .deviceID)
        host = try container.decode(String.self, forKey: .host)
        authorizer = try container.decode(String.self, forKey: .authorizer)
        agentKey = try container.decode(Data.self, forKey: .agentKey)
        pairingURL = try container.decodeIfPresent(URL.self, forKey: .pairingURL)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        sessions = try container.decodeIfPresent([String].self, forKey: .sessions) ?? [sessionID]
        if !sessions.contains(sessionID) { sessions.append(sessionID) }
        paired = try container.decode(Bool.self, forKey: .paired)
    }
}

enum PairingError: LocalizedError, Equatable {
    case badSession, notACode, noPairingURL, usedOrExpired

    var errorDescription: String? {
        switch self {
        case .badSession: return "The session id may contain only letters, digits, - and _."
        case .notACode: return "That is not a remote pairing code."
        case .noPairingURL: return "This code has no pairing URL. Start remote-agent pair with --pairing-url."
        case .usedOrExpired: return "The code was already used or has expired. Run remote-agent pair again."
        }
    }
}

/// Where the store keeps its data. Tests use memory.
protocol DeviceStorage {
    func loadDevices() throws -> [Device]
    func saveDevices(_ devices: [Device]) throws
    func secret(_ name: String) throws -> Data?
    func setSecret(_ name: String, _ value: Data?) throws
}

/// Paired devices and their credentials.
@MainActor
@Observable
final class DeviceStore {
    private(set) var devices: [Device] = []
    var lastError: String?

    private let storage: DeviceStorage

    init(storage: DeviceStorage) {
        self.storage = storage
        do { devices = try storage.loadDevices() } catch { lastError = "Cannot read paired devices: \(error)" }
    }

    static func live() -> DeviceStore { DeviceStore(storage: LiveDeviceStorage()) }

    /// Adds or replaces a device from a scanned code. Stores the IoT token and the one-time pairing secret.
    func add(code: PairingCode, token: String, sessionID: String) throws {
        let device = Device(
            deviceID: code.deviceID, host: code.host, authorizer: code.authorizer, agentKey: code.agentKey,
            pairingURL: code.pairingURL, sessionID: sessionID, paired: false)
        try storage.setSecret("token-\(code.deviceID)", Data(token.utf8))
        try storage.setSecret("secret-\(code.deviceID)", code.secret)
        devices.removeAll { $0.deviceID == code.deviceID }
        devices.append(device)
        try storage.saveDevices(devices)
    }

    /// Validates a scanned or pasted code, redeems the phone's IoT token and stores the device. A code that names a
    /// session (the Mac app's codes do) picks that session over `sessionID`. A code for a Mac that is already paired
    /// (same device and key) only adds its session: nothing is redeemed, and the unused offer expires on its own.
    func pair(
        uri: String, sessionID: String, client: PairingClient = HTTPPairingClient(),
        phoneKey: () throws -> NoiseKeyPair = PhoneIdentity.load
    ) async throws -> Device {
        guard let code = try? PairingCode(uri: uri.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw PairingError.notACode }
        let sessionID = code.sessionID ?? sessionID
        guard Topic.isSafeID(sessionID) else { throw PairingError.badSession }
        if let known = devices.first(where: { $0.deviceID == code.deviceID }), known.paired, known.agentKey == code.agentKey {
            setSession(sessionID, for: known.deviceID)
            return devices.first { $0.deviceID == known.deviceID } ?? known
        }
        guard code.pairingURL != nil else { throw PairingError.noPairingURL }
        let key = try phoneKey()
        let token: String
        do { token = try await client.redeem(code: code, phoneKey: key.publicKey) } catch PairingClientError.rejected(400) {
            throw PairingError.usedOrExpired
        }
        try add(code: code, token: token, sessionID: sessionID)
        guard let device = devices.first(where: { $0.deviceID == code.deviceID }) else { throw PairingError.notACode }
        return device
    }

    func token(for device: Device) -> String? {
        (try? storage.secret("token-\(device.deviceID)")).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) }
    }

    /// The pairing secret, only while the device is not paired yet.
    func pendingSecret(for device: Device) -> Data? {
        guard !device.paired else { return nil }
        return (try? storage.secret("secret-\(device.deviceID)")).flatMap { $0 }
    }

    /// Called once the agent accepted the pairing. The secret is single use, so it is deleted.
    func markPaired(_ deviceID: String) {
        guard let index = devices.firstIndex(where: { $0.deviceID == deviceID }), !devices[index].paired else { return }
        devices[index].paired = true
        do {
            try storage.setSecret("secret-\(deviceID)", nil)
            try storage.saveDevices(devices)
        } catch {
            lastError = "Cannot save pairing: \(error)"
        }
    }

    /// Makes `sessionID` the one that opens next, adding it to the device's sessions.
    func setSession(_ sessionID: String, for deviceID: String) {
        guard Topic.isSafeID(sessionID), let index = devices.firstIndex(where: { $0.deviceID == deviceID }) else { return }
        devices[index].sessionID = sessionID
        if !devices[index].sessions.contains(sessionID) { devices[index].sessions.append(sessionID) }
        try? storage.saveDevices(devices)
    }

    /// Forgets a session on this phone. The last one stays. The tmux session on the Mac is untouched.
    func removeSession(_ sessionID: String, for deviceID: String) {
        guard let index = devices.firstIndex(where: { $0.deviceID == deviceID }), devices[index].sessions.count > 1 else { return }
        devices[index].sessions.removeAll { $0 == sessionID }
        if devices[index].sessionID == sessionID, let first = devices[index].sessions.first { devices[index].sessionID = first }
        try? storage.saveDevices(devices)
    }

    func remove(_ deviceID: String) {
        devices.removeAll { $0.deviceID == deviceID }
        do {
            try storage.setSecret("token-\(deviceID)", nil)
            try storage.setSecret("secret-\(deviceID)", nil)
            try storage.saveDevices(devices)
        } catch {
            lastError = "Cannot remove device: \(error)"
        }
    }
}

/// Devices as JSON in Application Support, secrets in the Keychain.
struct LiveDeviceStorage: DeviceStorage {
    private var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("devices.json")
    }

    func loadDevices() throws -> [Device] {
        guard let data = FileManager.default.contents(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Device].self, from: data)
    }

    func saveDevices(_ devices: [Device]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(devices).write(to: url, options: [.atomic, .completeFileProtection])
    }

    func secret(_ name: String) throws -> Data? { try KeychainItem(account: name).read() }

    func setSecret(_ name: String, _ value: Data?) throws {
        if let value { try KeychainItem(account: name).write(value) } else { try KeychainItem(account: name).delete() }
    }
}

/// The phone's Noise static key. On a device every Keychain read needs Face ID, Touch ID or the passcode (ADR-004),
/// so the key is read once per app launch and kept in memory. The simulator has no passcode, so it skips that.
@MainActor
enum PhoneIdentity {
    private static var cached: NoiseKeyPair?

    static func load() throws -> NoiseKeyPair {
        if let cached { return cached }
        let key = try readKeychain()
        cached = key
        return key
    }

    private static func readKeychain() throws -> NoiseKeyPair {
        #if targetEnvironment(simulator)
        let presence = false
        #else
        let presence = true
        #endif
        return try KeychainKeyStore(account: "phone", requireUserPresence: presence).loadOrCreate()
    }
}
