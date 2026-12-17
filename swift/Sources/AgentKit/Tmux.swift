// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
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

    /// Finds tmux on `PATH`, then in the usual Homebrew locations. launchd starts the agent without the user's shell
    /// `PATH`, so the service records the absolute path at install time. Version-manager shims (mise, asdf) are
    /// skipped: they pick the version from the current directory and fail under launchd.
    public static func find(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let directories = path.filter { !$0.contains("/shims") } + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        let found = directories.map { $0 + "/tmux" }.first { FileManager.default.isExecutableFile(atPath: $0) }
        return found ?? miseInstall(home: environment["HOME"] ?? NSHomeDirectory())
    }

    /// The newest tmux installed by mise. The binary itself, not the shim, so it works from any directory.
    static func miseInstall(home: String) -> String? {
        let root = URL(fileURLWithPath: home).appendingPathComponent(".local/share/mise/installs/tmux")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { root.appendingPathComponent($0).appendingPathComponent("tmux").path }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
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

    /// argv that attaches to the session, creating it with `program` (in `directory`) when it does not exist yet.
    public func attachCommand(sessionID: String, program: [String], directory: String? = nil) -> [String] {
        [executable, "-S", socket.path, "-f", configFile.path, "new-session", "-A", "-s", Tmux.sessionName(sessionID)]
            + Tmux.directoryArguments(directory) + program
    }

    /// Creates the session detached if it does not exist, so tmux's own errors can be read and logged (an attached
    /// client prints them on the PTY instead). Returns tmux's message on failure.
    /// `directory` is where `program` starts. It applies only when the session is created.
    public func ensureSession(sessionID: String, program: [String], directory: String? = nil) -> String? {
        if hasSession(sessionID) { return nil }
        let (status, output) = capture(
            ["-f", configFile.path, "new-session", "-d", "-s", Tmux.sessionName(sessionID)] + Tmux.directoryArguments(directory) + program)
        return status == 0 ? nil : "tmux exited with \(status): \(output.trimmingCharacters(in: .whitespacesAndNewlines))"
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

    private static func directoryArguments(_ directory: String?) -> [String] {
        directory.map { ["-c", $0] } ?? []
    }

    private func capture(_ arguments: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-S", socket.path] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data.prefix(500), as: UTF8.self))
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
#endif
