// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import XCTest
import RemoteCore
@testable import AgentKit

final class AgentSessionTests: XCTestCase {
    private final class Output {
        private let lock = NSLock()
        private var bytes = Data()
        func append(_ data: Data) { lock.lock(); bytes.append(data); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: bytes, as: UTF8.self) }
    }

    private func config(_ transport: Transport, role: LinkRole, prefix: String) -> SessionLinkConfig {
        SessionLinkConfig(
            transport: transport, role: role, deviceID: "mac", sessionID: "s1", clientIDPrefix: prefix,
            ackEvery: 4, ackInterval: 0.02,
            session: { config in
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
            })
    }

    private func eventually(_ message: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), message)
    }

    func testShellSessionSurvivesPhoneReconnect() async throws {
        let broker = FakeBroker()
        let agentTransport = broker.makeClient()
        let phoneTransport = broker.makeClient()
        let pty = try PTY(path: "/bin/sh", arguments: ["-c", "stty -echo; echo ready; cat"])
        let agentLink = try SessionLink(config(agentTransport, role: .agent, prefix: "agent"))
        let phoneLink = try SessionLink(config(phoneTransport, role: .phone, prefix: "phone"))
        let shown = Output()
        phoneLink.onData = { shown.append($0) }

        let agentTask = Task { await AgentSession(pty: pty, link: agentLink).run() }
        let phoneTask = Task { await phoneLink.run() }
        await eventually("connected") { agentLink.state == .connected && phoneLink.state == .connected }

        await eventually("shell ready") { shown.text.contains("ready") }
        await phoneLink.send(Data("first\n".utf8))
        await eventually("echoed") { shown.text.contains("first") }

        let phoneID = phoneTransport.clientID
        broker.drop(clientID: phoneID)
        await eventually("phone left") { phoneLink.state != .connected }
        await phoneLink.send(Data("typed-offline\n".utf8))
        await eventually("phone back") { phoneLink.state == .connected && phoneTransport.clientID != phoneID }
        await eventually("offline input reached the shell and came back") { shown.text.contains("typed-offline") }

        XCTAssertEqual(shown.text.components(separatedBy: "typed-offline").count, 2, "echoed exactly once")
        XCTAssertEqual(shown.text.components(separatedBy: "first").count, 2, "echoed exactly once")

        pty.close()
        agentTask.cancel()
        phoneTask.cancel()
        _ = await agentTask.value
        await phoneTask.value
    }
}
#endif
