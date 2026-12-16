import Foundation

/// The agent's tmux server (ADR-006). It has its own socket file and config in the agent's state directory, so the
/// user's tmux is untouched, and the socket does not depend on `TMPDIR` (which differs under launchd).
/// Attach locally with `tmux -S "<state dir>/tmux.sock" attach -t remote-<session>`.
public struct Tmux {
    /// macOS limits a Unix socket path to 104 bytes.
    public static let maxSocketPath = 103

    public let executable: String
    public let configFile: URL
    public let socket: URL

    /// Finds tmux on `PATH`, then in the usual Homebrew and mise locations. launchd starts the agent without the
    /// user's shell `PATH`, so the service records the absolute path at install time.
    public static func find(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let candidates = path + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        return candidates.map { $0 + "/tmux" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Writes the config next to the agent state. It applies when the tmux server starts.
    public init(executable: String, stateDirectory: URL) throws {
        self.executable = executable
        socket = stateDirectory.appendingPathComponent("tmux.sock")
        guard socket.path.utf8.count <= Tmux.maxSocketPath else { throw TmuxError.socketPathTooLong(socket.path) }
        configFile = stateDirectory.appendingPathComponent("tmux.conf")
        let config = """
            # Written by remote-agent. A phone screen has no room for a status line.
            set -g status off
            # Esc reaches vim and kiro-cli at once instead of after tmux's escape delay.
            set -sg escape-time 0
            # The most recently active client (the phone, or a local attach) decides the window size.
            set -g window-size latest
            set -g history-limit 10000
            # When a session ends, its client exits. It must never switch to another session.
            set -g detach-on-destroy on
            """
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        try Data(config.utf8).write(to: configFile, options: .atomic)
    }

    public static func sessionName(_ sessionID: String) -> String { "remote-\(sessionID)" }

    /// argv that attaches to the session, creating it with `program` when it does not exist yet.
    public func attachCommand(sessionID: String, program: [String]) -> [String] {
        [executable, "-S", socket.path, "-f", configFile.path, "new-session", "-A", "-s", Tmux.sessionName(sessionID)] + program
    }

    /// Repaints the tmux client attached on `terminal` (the agent's PTY), which resends the whole screen.
    public func redraw(terminal: String) {
        run(["refresh-client", "-t", terminal])
    }

    public func hasSession(_ sessionID: String) -> Bool {
        run(["has-session", "-t", Tmux.sessionName(sessionID)]) == 0
    }

    public func killSession(_ sessionID: String) {
        run(["kill-session", "-t", Tmux.sessionName(sessionID)])
    }

    /// Stops this socket's tmux server and every session on it. For tests.
    public func killServer() {
        run(["kill-server"])
    }

    @discardableResult
    private func run(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-S", socket.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

public enum TmuxError: Error, Equatable {
    case socketPathTooLong(String)
}
