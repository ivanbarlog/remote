import Foundation
import RemoteCore

/// Where the agent keeps its key and allow list: the macOS Keychain and `~/Library/Application Support/remote`
/// (or `$REMOTE_STATE_DIR`). On Linux the key is a 0600 file in the same directory.
public struct AgentIdentity {
    public let key: NoiseKeyPair
    public let allowList: AllowList
    public let stateDirectory: URL

    public static func load(deviceID: String, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> AgentIdentity {
        let directory = stateDirectory(environment)
        #if canImport(Security)
        let store: KeyStore = environment["REMOTE_KEY_FILE"] == "1"
            ? FileKeyStore(url: directory.appendingPathComponent("\(deviceID).key"))
            : KeychainKeyStore(account: "agent-\(deviceID)")
        #else
        let store: KeyStore = FileKeyStore(url: directory.appendingPathComponent("\(deviceID).key"))
        #endif
        let allow = try AllowList(store: FileAllowListStore(url: directory.appendingPathComponent("\(deviceID)-phones.json")))
        return AgentIdentity(key: try store.loadOrCreate(), allowList: allow, stateDirectory: directory)
    }

    static func stateDirectory(_ environment: [String: String]) -> URL {
        if let custom = environment["REMOTE_STATE_DIR"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config")
        return base.appendingPathComponent("remote")
    }
}

/// Fingerprint shown to the user when listing or revoking phones: the first 8 bytes of the key in hex.
public func keyFingerprint(_ key: Data) -> String {
    key.prefix(8).map { String(format: "%02x", $0) }.joined()
}
