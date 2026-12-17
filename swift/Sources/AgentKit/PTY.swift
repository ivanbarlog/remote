// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import CPty
import Foundation

import Darwin

public enum PTYError: Error, Equatable {
    case spawnFailed(Int32)
    case resizeFailed(Int32)
}

/// A command attached to a pseudo terminal, started with `forkpty` through the `CPty` shim.
public final class PTY {
    private let master: Int32
    private let pid: pid_t
    private let lock = NSLock()
    private var closed = false

    /// Runs `path` with `arguments` (argv[0] is added) on a new PTY.
    public init(path: String, arguments: [String] = [], rows: UInt16 = 24, cols: UInt16 = 80) throws {
        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var fd: Int32 = -1
        var child: pid_t = 0
        guard cpty_spawn(path, argv, rows, cols, &fd, &child) == 0 else { throw PTYError.spawnFailed(errno) }
        master = fd
        pid = child
    }

    /// Reads up to `max` bytes. Returns empty `Data` at end of output (the child closed the terminal).
    public func read(max: Int = 4096) -> Data {
        var buf = [UInt8](repeating: 0, count: max)
        while true {
            let n = buf.withUnsafeMutableBytes { sysRead(master, $0.baseAddress, max) }
            if n > 0 { return Data(buf[0..<n]) }
            if n < 0 && errno == EINTR { continue }
            return Data() // EOF, or EIO once the child has exited
        }
    }

    public func write(_ data: Data) {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = sysWrite(master, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return }
                offset += n
            }
        }
    }

    /// The terminal device path of the child side, for example `/dev/ttys004`.
    public var terminalName: String? {
        var buffer = [CChar](repeating: 0, count: 128)
        guard cpty_slave_name(master, &buffer, UInt(buffer.count)) == 0 else { return nil }
        return String(cString: buffer)
    }

    public func resize(rows: UInt16, cols: UInt16) throws {
        guard cpty_resize(master, rows, cols) == 0 else { throw PTYError.resizeFailed(errno) }
    }

    /// Blocks until the command exits and returns its exit status (128 + signal when killed).
    @discardableResult
    public func wait() -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        if status & 0x7f == 0 { return (status >> 8) & 0xff }
        return 128 + (status & 0x7f)
    }

    /// Kills the command if it is still running and closes the terminal.
    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        kill(pid, SIGKILL)
        _ = sysClose(master)
    }

    deinit { close() }
}

private func sysRead(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ n: Int) -> Int {
    return Darwin.read(fd, buf, n)
}

private func sysWrite(_ fd: Int32, _ buf: UnsafeRawPointer, _ n: Int) -> Int {
    return Darwin.write(fd, buf, n)
}

private func sysClose(_ fd: Int32) -> Int32 {
    return Darwin.close(fd)
}
#endif
