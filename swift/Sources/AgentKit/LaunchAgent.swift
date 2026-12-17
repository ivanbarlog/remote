// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import Foundation

/// The per-user launchd service that keeps `remote-agent run` alive (M6). Runs while the user is logged in, restarts
/// the agent when it exits, and logs to `~/Library/Logs/remote-agent/`. The plist holds no secrets: the token is in
/// the Keychain and the settings in the agent's state directory.
public struct LaunchAgent: Equatable {
    public var deviceID: String
    public var sessionID: String
    /// Absolute path of the agent binary.
    public var executable: String
    /// Absolute path of tmux, because launchd does not load the user's shell PATH.
    public var tmux: String?
    public var program: [String]
    /// Folder the session's program starts in. Nil: the agent's working directory (the home folder under launchd).
    public var directory: String?
    public var stateDirectory: URL?
    public var home: URL

    public init(deviceID: String, sessionID: String, executable: String, tmux: String?, program: [String],
                directory: String? = nil, stateDirectory: URL? = nil,
                home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.deviceID = deviceID
        self.sessionID = sessionID
        self.executable = executable
        self.tmux = tmux
        self.program = program
        self.directory = directory
        self.stateDirectory = stateDirectory
        self.home = home
    }

    public var label: String { "sk.barlog.remote-agent.\(deviceID).\(sessionID)" }
    public var plistURL: URL { home.appendingPathComponent("Library/LaunchAgents/\(label).plist") }
    public var logURL: URL { home.appendingPathComponent("Library/Logs/remote-agent/\(deviceID)-\(sessionID).log") }

    public var arguments: [String] {
        var arguments = [executable, "run", "--device-id", deviceID, "--session", sessionID]
        if let tmux { arguments += ["--tmux", tmux] } else { arguments.append("--no-tmux") }
        if let directory { arguments += ["--cwd", directory] }
        if !program.isEmpty { arguments += ["--"] + program }
        return arguments
    }

    public func plist() throws -> Data {
        var environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        if let stateDirectory { environment["REMOTE_STATE_DIR"] = stateDirectory.path }
        if ProcessInfo.processInfo.environment["REMOTE_KEY_FILE"] == "1" { environment["REMOTE_KEY_FILE"] = "1" } // tests
        let dictionary: [String: Any] = [
            "Label": label,
            "ProgramArguments": arguments,
            "RunAtLoad": true,
            "KeepAlive": true,
            // A crash loop (for example a missing token) retries every 30 s instead of spinning.
            "ThrottleInterval": 30,
            "ProcessType": "Interactive",
            // launchd starts in /. A new tmux session starts in the agent's directory unless --cwd says otherwise.
            "WorkingDirectory": directory ?? home.path,
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path,
            "EnvironmentVariables": environment,
        ]
        return try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
    }

    /// Writes the plist and (re)loads it into the user's launchd domain.
    public func install() throws {
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = LaunchAgent.launchctl(["bootout", domain, plistURL.path])
        try plist().write(to: plistURL, options: .atomic)
        let status = LaunchAgent.launchctl(["bootstrap", domain, plistURL.path])
        guard status == 0 else { throw LaunchAgentError.launchctl(status) }
    }

    /// Stops the service and removes the plist. The tmux session keeps running until it is ended.
    public func uninstall() throws {
        _ = LaunchAgent.launchctl(["bootout", domain, plistURL.path])
        if FileManager.default.fileExists(atPath: plistURL.path) { try FileManager.default.removeItem(at: plistURL) }
    }

    public var isLoaded: Bool { LaunchAgent.launchctl(["print", "\(domain)/\(label)"]) == 0 }

    private var domain: String { "gui/\(getuid())" }

    private static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

public enum LaunchAgentError: Error, Equatable {
    case launchctl(Int32)
}
#endif
