import Foundation

/// Runs the `remote-agent` command line tool. The app owns no session itself: every folder is a launchd service that
/// `remote-agent service install` creates, so sessions keep running when the app quits.
struct AgentCLI {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Output {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    /// The installed agent. The service plist records this path, so it must not live inside a build folder.
    /// `make mac-app` installs it to ~/.local/bin.
    static func find() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/remote-agent", "/opt/homebrew/bin/remote-agent", "/usr/local/bin/remote-agent"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    let executable: String

    /// Runs the agent off the main thread. Throws with the agent's own message when it exits non-zero.
    @discardableResult
    func run(_ arguments: [String], environment extra: [String: String] = [:]) async throws -> String {
        let output = try await Self.launch(executable: executable, arguments: arguments, environment: extra)
        guard output.status == 0 else {
            let message = output.stderr.isEmpty ? output.stdout : output.stderr
            throw Failure(message: message.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "remote-agent: ", with: ""))
        }
        return output.stdout
    }

    private static func launch(executable: String, arguments: [String], environment extra: [String: String]) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                var environment = ProcessInfo.processInfo.environment
                environment.merge(extra) { _, new in new }
                process.environment = environment
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err
                process.standardInput = FileHandle.nullDevice
                do { try process.run() } catch {
                    continuation.resume(throwing: error)
                    return
                }
                let stdout = out.fileHandleForReading.readDataToEndOfFile()
                let stderr = err.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: Output(
                    status: process.terminationStatus, stdout: String(decoding: stdout, as: UTF8.self),
                    stderr: String(decoding: stderr, as: UTF8.self)))
            }
        }
    }
}
