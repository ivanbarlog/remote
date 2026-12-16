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
    var sessionID: String
    /// False until the first session completes the Noise handshake with the pairing secret.
    var paired: Bool

    var id: String { deviceID }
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

    /// Validates a scanned or pasted code, redeems the phone's IoT token and stores the device.
    func pair(
        uri: String, sessionID: String, client: PairingClient = HTTPPairingClient(),
        phoneKey: () throws -> NoiseKeyPair = PhoneIdentity.load
    ) async throws -> Device {
        guard Topic.isSafeID(sessionID) else { throw PairingError.badSession }
        guard let code = try? PairingCode(uri: uri.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw PairingError.notACode }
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

    func setSession(_ sessionID: String, for deviceID: String) {
        guard Topic.isSafeID(sessionID), let index = devices.firstIndex(where: { $0.deviceID == deviceID }) else { return }
        devices[index].sessionID = sessionID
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

/// The phone's Noise static key. On a device every read needs Face ID, Touch ID or the passcode (ADR-004).
/// The simulator has no passcode, so it skips that.
enum PhoneIdentity {
    static func load() throws -> NoiseKeyPair {
        #if targetEnvironment(simulator)
        let presence = false
        #else
        let presence = true
        #endif
        return try KeychainKeyStore(account: "phone", requireUserPresence: presence).loadOrCreate()
    }
}
