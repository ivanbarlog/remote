// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import XCTest
@testable import AgentKit

final class ServiceTests: XCTestCase {
    func testPlistRunsTheAgentWithAbsolutePathsAndNoSecrets() throws {
        let agent = LaunchAgent(
            deviceID: "mac1", sessionID: "main", executable: "/usr/local/bin/remote-agent", tmux: "/opt/homebrew/bin/tmux",
            program: ["kiro-cli"], home: URL(fileURLWithPath: "/Users/someone"))
        XCTAssertEqual(agent.label, "sk.barlog.remote-agent.mac1.main")
        XCTAssertEqual(agent.plistURL.path, "/Users/someone/Library/LaunchAgents/sk.barlog.remote-agent.mac1.main.plist")
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: agent.plist(), format: nil) as? [String: Any])
        XCTAssertEqual(plist["ProgramArguments"] as? [String], [
            "/usr/local/bin/remote-agent", "run", "--device-id", "mac1", "--session", "main",
            "--tmux", "/opt/homebrew/bin/tmux", "--", "kiro-cli",
        ])
        XCTAssertEqual(plist["KeepAlive"] as? Bool, true)
        XCTAssertEqual(plist["WorkingDirectory"] as? String, "/Users/someone", "not /, where launchd starts")
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["StandardErrorPath"] as? String, "/Users/someone/Library/Logs/remote-agent/mac1-main.log")
        let text = String(decoding: try agent.plist(), as: UTF8.self)
        XCTAssertFalse(text.contains("TOKEN"), "the token stays in the Keychain")
    }

    func testWithoutTmuxThePlistSaysSo() {
        let agent = LaunchAgent(deviceID: "d", sessionID: "s", executable: "/x", tmux: nil, program: [])
        XCTAssertEqual(agent.arguments, ["/x", "run", "--device-id", "d", "--session", "s", "--no-tmux"])
    }

    func testFolderIsPassedToTheAgent() {
        let agent = LaunchAgent(deviceID: "d", sessionID: "s", executable: "/x", tmux: "/t", program: [], directory: "/Users/me/code")
        XCTAssertEqual(agent.arguments, ["/x", "run", "--device-id", "d", "--session", "s", "--tmux", "/t", "--cwd", "/Users/me/code"])
    }

    func testConfigRoundTripsPrivately() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = AgentConfig(endpoint: "e.iot", authorizer: "remote-authorizer", pairingURL: URL(string: "https://p.example/"))
        try config.save(deviceID: "mac1", stateDirectory: directory)
        XCTAssertEqual(try AgentConfig.load(deviceID: "mac1", stateDirectory: directory), config)
        XCTAssertNil(try AgentConfig.load(deviceID: "other", stateDirectory: directory))
        let attributes = try FileManager.default.attributesOfItem(atPath: AgentConfig.url(deviceID: "mac1", stateDirectory: directory).path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testSocketPathLimitIsEnforced() {
        let long = URL(fileURLWithPath: "/tmp/" + String(repeating: "x", count: 120))
        XCTAssertThrowsError(try Tmux(executable: "/bin/echo", stateDirectory: long))
    }
}

final class TmuxFindTests: XCTestCase {
    func testShimsAreSkipped() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("find-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let shims = root.appendingPathComponent("mise/shims"), real = root.appendingPathComponent("bin")
        for directory in [shims, real] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: directory.appendingPathComponent("tmux").path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        }
        let found = Tmux.find(environment: ["PATH": "\(shims.path):\(real.path)", "HOME": root.path])
        XCTAssertEqual(found, real.appendingPathComponent("tmux").path)
    }
}
#endif
