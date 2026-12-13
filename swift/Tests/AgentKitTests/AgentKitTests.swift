import Foundation
import XCTest
@testable import AgentKit

final class AgentKitTests: XCTestCase {
    func testStartEcho() throws {
        let pty = try PTY(path: "/bin/sh", arguments: ["-c", "echo hi-from-pty"])
        defer { pty.close() }
        var out = Data()
        while true {
            let chunk = pty.read()
            if chunk.isEmpty { break }
            out.append(chunk)
        }
        XCTAssertEqual(pty.wait(), 0)
        XCTAssertTrue(String(decoding: out, as: UTF8.self).contains("hi-from-pty"))
    }

    func testResize() throws {
        let pty = try PTY(path: "/bin/sh", arguments: ["-c", "sleep 5"])
        defer { pty.close() }
        XCTAssertNoThrow(try pty.resize(rows: 40, cols: 120))
    }

    func testSpawnFailure() {
        // execv fails in the child, which exits 127.
        let pty = try? PTY(path: "/nonexistent/binary")
        XCTAssertEqual(pty?.wait(), 127)
    }

    func testLoopback() async throws {
        let out = try await Loopback.run(deviceID: "mac1")
        XCTAssertTrue(String(decoding: out, as: UTF8.self).contains("loopback-ok"))
    }
}
