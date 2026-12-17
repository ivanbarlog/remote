// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import Foundation
import RemoteCore

/// Connects a `PTY` to a `SessionLink`: PTY output becomes sequenced `data` frames, inbound `data`
/// is written to the PTY, `resize` and `signal` frames act on it.
///
/// `onRedraw` repaints the screen (tmux `refresh-client`). It runs when the phone reports lost output (signal
/// `REDRAW`) and when a new phone process connects, because neither has the current screen.
public final class AgentSession {
    public static let redrawSignal = "REDRAW"

    private let pty: PTY
    private let link: SessionLink

    /// `inputFilter` rewrites phone input before the PTY sees it (`TerminalReplies.strip` under tmux).
    public init(pty: PTY, link: SessionLink, onRedraw: (() -> Void)? = nil, inputFilter: ((Data) -> Data)? = nil) {
        self.pty = pty
        self.link = link
        link.onData = { [pty] bytes in
            let input = inputFilter?(bytes) ?? bytes
            if !input.isEmpty { pty.write(input) }
        }
        link.onControl = { [pty] message in
            if message.kind == .resize { try? pty.resize(rows: message.rows, cols: message.cols) }
            guard message.kind == .signal else { return }
            if message.signal == AgentSession.redrawSignal {
                onRedraw?()
            } else if let byte = AgentSession.signalByte(message.signal) {
                pty.write(Data([byte]))
            }
        }
        link.onPeerRestarted = onRedraw
    }

    /// Pumps PTY output into the link and runs the link until the command ends or the task is cancelled.
    ///
    /// When the command ends, the phone gets `close` and the exit status is returned. Cancelling detaches instead:
    /// the PTY closes (which only ends a tmux client, not the tmux session), no `close` is sent, and nil is returned.
    public func run() async -> Int32? {
        let link = self.link
        let pty = self.pty
        let runner = Task { await link.run() }
        let status: Int32 = await withTaskCancellationHandler {
            await Task.detached {
                while true {
                    let chunk = pty.read()
                    if chunk.isEmpty { break }
                    await link.send(chunk)
                }
                return pty.wait()
            }.value
        } onCancel: {
            pty.close()
        }
        if Task.isCancelled {
            runner.cancel()
            await runner.value
            return nil
        }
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
#endif
