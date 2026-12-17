// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import Foundation
import RemoteCore

/// Connection settings saved by `remote-agent login`, so later commands and the launchd service need only the device
/// and session. The token is not in here: it is in the Keychain (`AgentConfig.tokenItem`).
public struct AgentConfig: Codable, Equatable {
    public var endpoint: String
    public var authorizer: String
    public var port: Int
    public var pairingURL: URL?

    public init(endpoint: String, authorizer: String, port: Int = 443, pairingURL: URL? = nil) {
        self.endpoint = endpoint
        self.authorizer = authorizer
        self.port = port
        self.pairingURL = pairingURL
    }

    public static func url(deviceID: String, stateDirectory: URL) -> URL {
        stateDirectory.appendingPathComponent("\(deviceID)-config.json")
    }

    public static func load(deviceID: String, stateDirectory: URL) throws -> AgentConfig? {
        guard let data = FileManager.default.contents(atPath: url(deviceID: deviceID, stateDirectory: stateDirectory).path) else { return nil }
        return try JSONDecoder().decode(AgentConfig.self, from: data)
    }

    public func save(deviceID: String, stateDirectory: URL) throws {
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = AgentConfig.url(deviceID: deviceID, stateDirectory: stateDirectory)
        FileManager.default.createFile(atPath: file.path, contents: try encoder.encode(self), attributes: [.posixPermissions: 0o600])
    }

    /// Reads the agent's IoT token. Login Keychain normally; a 0600 file in the state directory when
    /// `REMOTE_KEY_FILE=1` (tests, so they never wait on a Keychain prompt).
    public static func readToken(deviceID: String, stateDirectory: URL,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) throws -> String? {
        let data: Data?
        if environment["REMOTE_KEY_FILE"] == "1" {
            data = FileManager.default.contents(atPath: tokenFile(deviceID: deviceID, stateDirectory: stateDirectory).path)
        } else {
            data = try tokenItem(deviceID: deviceID).read()
        }
        return data.map { String(decoding: $0, as: UTF8.self) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func writeToken(_ token: String, deviceID: String, stateDirectory: URL,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        if environment["REMOTE_KEY_FILE"] == "1" {
            try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            FileManager.default.createFile(
                atPath: tokenFile(deviceID: deviceID, stateDirectory: stateDirectory).path, contents: Data(token.utf8),
                attributes: [.posixPermissions: 0o600])
        } else {
            try tokenItem(deviceID: deviceID).write(Data(token.utf8))
        }
    }

    /// The Keychain item. macOS ties it to the binary's code signature, so a rebuilt (unsigned) agent asks once to
    /// read it: choose Always Allow.
    static func tokenItem(deviceID: String) -> KeychainItem {
        KeychainItem(account: "agent-token-\(deviceID)")
    }

    static func tokenFile(deviceID: String, stateDirectory: URL) -> URL {
        stateDirectory.appendingPathComponent("\(deviceID).token")
    }
}
#endif
