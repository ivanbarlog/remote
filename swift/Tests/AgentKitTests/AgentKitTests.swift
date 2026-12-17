// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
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

final class PTYDescriptorTests: XCTestCase {
    func testChildDoesNotInheritOpenDescriptors() throws {
        let pipe = Pipe()
        // Park an open descriptor at 200, far above anything the child's shell opens itself.
        let probe = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_DUPFD, 200)
        XCTAssertGreaterThanOrEqual(probe, 200)
        defer { close(probe) }
        let pty = try PTY(path: "/bin/sh", arguments: ["-c", "ls /dev/fd | tr '\\n' ' '"])
        defer { pty.close() }
        var output = Data()
        while true {
            let chunk = pty.read()
            if chunk.isEmpty { break }
            output.append(chunk)
        }
        let listed = String(decoding: output, as: UTF8.self).split(separator: " ").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        XCTAssertTrue(listed.contains(0), "sanity: the listing worked: \(listed)")
        XCTAssertFalse(listed.contains(Int(probe)), "child inherited fd \(probe): \(listed)")
    }
}

final class PTYSignalTests: XCTestCase {
    /// The agent spawns from a Swift concurrency worker thread, which blocks most signals. The child must not inherit
    /// that, or Ctrl-C does nothing and tmux never sees its shell exit.
    func testChildFromWorkerThreadReceivesSignals() async throws {
        let output: String = try await Task.detached {
            let pty = try PTY(path: "/bin/sh", arguments: ["-c", "kill -TERM $$; echo still-alive"])
            defer { pty.close() }
            var bytes = Data()
            while true {
                let chunk = pty.read()
                if chunk.isEmpty { break }
                bytes.append(chunk)
            }
            XCTAssertEqual(pty.wait(), 128 + 15, "killed by SIGTERM")
            return String(decoding: bytes, as: UTF8.self)
        }.value
        XCTAssertFalse(output.contains("still-alive"))
    }
}
#endif
