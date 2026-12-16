import Foundation
import RemoteCore

/// Connects a `PTY` to a `SessionLink`: PTY output becomes sequenced `data` frames, inbound `data`
/// is written to the PTY, `resize` and `signal` frames act on it.
public final class AgentSession {
    private let pty: PTY
    private let link: SessionLink

    public init(pty: PTY, link: SessionLink) {
        self.pty = pty
        self.link = link
        link.onData = { [pty] bytes in pty.write(bytes) }
        link.onControl = { [pty] message in
            if message.kind == .resize { try? pty.resize(rows: message.rows, cols: message.cols) }
            if message.kind == .signal, let byte = AgentSession.signalByte(message.signal) { pty.write(Data([byte])) }
        }
    }

    /// Pumps PTY output into the link and runs the link until the task is cancelled or the PTY ends.
    /// Returns the exit status of the command, or nil when cancelled first.
    public func run() async -> Int32? {
        let link = self.link
        let pty = self.pty
        let runner = Task { await link.run() }
        let status: Int32 = await Task.detached {
            while true {
                let chunk = pty.read()
                if chunk.isEmpty { break }
                await link.send(chunk)
            }
            return pty.wait()
        }.value
        var close = Message(kind: .close)
        close.reason = "exit \(status)"
        await link.sendControl(close)
        runner.cancel()
        await runner.value
        return status
    }

    /// Terminal control byte for a signal name. Only the keyboard-generated signals are mapped.
    static func signalByte(_ name: String) -> UInt8? {
        switch name {
        case "INT": return 0x03
        case "QUIT": return 0x1C
        case "TSTP": return 0x1A
        default: return nil
        }
    }
}
