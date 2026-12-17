// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import XCTest
import RemoteCore
@testable import AgentKit

/// Needs tmux (pinned in mise.toml). Skipped when it is not installed.
final class TmuxTests: XCTestCase {
    /// tmux refuses to attach without TERM ("terminal does not support clear"). CI has none; the agent sets it in
    /// `prepareEnvironment`, and the PTY child inherits this process's environment.
    override func setUp() {
        setenv("TERM", "xterm-256color", 1)
    }

    private final class Screen {
        private let lock = NSLock()
        private var bytes = Data()
        func append(_ data: Data) { lock.lock(); bytes.append(data); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: bytes, as: UTF8.self) }
    }

    private func fastSession(_ config: SessionConfig) -> SessionConfig {
        var config = config
        config.stableAfter = 1e6
        config.sleep = { seconds in
            if seconds >= 1e6 {
                while !Task.isCancelled { try await Task.sleep(nanoseconds: 1_000_000) }
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return config
    }

    private func link(_ transport: Transport, role: LinkRole, session: String) throws -> SessionLink {
        try SessionLink(SessionLinkConfig(
            transport: transport, role: role, deviceID: "mac1", sessionID: session,
            clientIDPrefix: role == .agent ? "agent-mac1" : "phone-mac1", ackEvery: 4, ackInterval: 0.02, session: fastSession))
    }

    private func eventually(_ message: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), message)
    }

    func testSessionStartsInTheGivenFolder() throws {
        guard let executable = Tmux.find() else { throw XCTSkip("tmux not installed") }
        let state = URL(fileURLWithPath: "/tmp/rt-\(UUID().uuidString.prefix(8))")
        let folder = state.appendingPathComponent("work folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: state) }
        let tmux = try Tmux(executable: executable, stateDirectory: state)
        defer { tmux.killServer() }
        let marker = state.appendingPathComponent("pwd.txt")
        XCTAssertNil(tmux.ensureSession(sessionID: "cwd", program: ["/bin/sh", "-c", "pwd -P > '\(marker.path)'; sleep 5"],
                                        directory: folder.path))
        let deadline = Date().addingTimeInterval(5)
        while FileManager.default.contents(atPath: marker.path)?.isEmpty ?? true, Date() < deadline { usleep(20_000) }
        let written = String(decoding: FileManager.default.contents(atPath: marker.path) ?? Data(), as: UTF8.self)
        // /tmp is a symlink to /private/tmp, and pwd -P prints the real path.
        XCTAssertTrue(written.trimmingCharacters(in: .newlines).hasSuffix(folder.path), written)
    }

    func testShellStateSurvivesAgentRestart() async throws {
        guard let executable = Tmux.find() else { throw XCTSkip("tmux not installed") }
        // A private state directory (and so socket), short enough for the socket path limit.
        let state = URL(fileURLWithPath: "/tmp/rt-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: state) }
        let tmux = try Tmux(executable: executable, stateDirectory: state)
        let session = "test"
        defer { tmux.killServer() }

        let broker = FakeBroker()
        let phone = try link(broker.makeClient(), role: .phone, session: session)
        let screen = Screen()
        phone.onData = { screen.append($0) }
        let phoneTask = Task { await phone.run() }

        func startAgent() throws -> (Task<Int32?, Never>, SessionLink) {
            let agentLink = try link(broker.makeClient(), role: .agent, session: session)
            let command = tmux.attachCommand(sessionID: session, program: ["/bin/sh"])
            let pty = try PTY(path: command[0], arguments: Array(command.dropFirst()), rows: 24, cols: 80)
            let terminal = pty.terminalName
            let agent = AgentSession(pty: pty, link: agentLink, onRedraw: { if let terminal { tmux.redraw(terminal: terminal) } })
            return (Task { await agent.run() }, agentLink)
        }

        var (agentTask, agentLink) = try startAgent()
        await eventually("connected") { agentLink.state == .connected && phone.state == .connected }
        await phone.send(Data("MARK=kept-across-restart; echo started-$MARK\n".utf8))
        await eventually("shell answered") { screen.text.contains("started-kept-across-restart") }

        agentTask.cancel() // the agent process stops; tmux keeps the shell
        let detached = await agentTask.value
        XCTAssertNil(detached, "a detached agent reports no exit")
        XCTAssertTrue(tmux.hasSession(session), "the tmux session outlives the agent")

        (agentTask, agentLink) = try startAgent()
        await eventually("new agent connected") { agentLink.state == .connected }
        await phone.send(Data("echo again-$MARK\n".utf8))
        await eventually("same shell, same variable") { screen.text.contains("again-kept-across-restart") }

        // The phone's viewport size reaches the program inside tmux.
        var resize = Message(kind: .resize)
        resize.rows = 40
        resize.cols = 100
        await phone.sendControl(resize)
        try await Task.sleep(nanoseconds: 300_000_000)
        await phone.send(Data("echo size-$(stty size | tr ' ' x)\n".utf8))
        await eventually("resize applied inside tmux") { screen.text.contains("size-40x100") }

        await phone.send(Data("exit\n".utf8))
        let status = await agentTask.value
        XCTAssertEqual(status, 0, "exiting the shell ends the session")
        phoneTask.cancel()
        await phoneTask.value
    }
}
#endif
