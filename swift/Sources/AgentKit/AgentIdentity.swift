// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import Foundation
import RemoteCore

/// Where the agent keeps its key and allow list: the macOS Keychain and `~/Library/Application Support/remote`
/// (or `$REMOTE_STATE_DIR`). `REMOTE_KEY_FILE=1` keeps the key in a 0600 file there instead, for tests.
public struct AgentIdentity {
    public let key: NoiseKeyPair
    public let allowList: AllowList
    public let stateDirectory: URL

    public static func load(deviceID: String, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> AgentIdentity {
        let directory = stateDirectory(environment)
        let store: KeyStore = environment["REMOTE_KEY_FILE"] == "1"
            ? FileKeyStore(url: directory.appendingPathComponent("\(deviceID).key"))
            : KeychainKeyStore(account: "agent-\(deviceID)")
        let allow = try AllowList(store: FileAllowListStore(url: directory.appendingPathComponent("\(deviceID)-phones.json")))
        return AgentIdentity(key: try store.loadOrCreate(), allowList: allow, stateDirectory: directory)
    }

    public static func stateDirectory(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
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
#endif
