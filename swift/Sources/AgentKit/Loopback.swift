// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import Foundation
import RemoteCore

public enum Loopback {
    /// Runs `command` on a PTY, publishes its output as `data` frames over an in-memory broker,
    /// and reads them back the way the phone side would. Returns the bytes the phone received.
    public static func run(deviceID: String, command: [String] = ["/bin/sh", "-c", "echo loopback-ok"]) async throws -> Data {
        let channel = try Topic.sessionChannel(sessionID: "loopback", name: "out")
        let outTopic = try Topic.build(scope: "remote", group: deviceID, channel: channel)

        let broker = FakeBroker()
        let agent = broker.makeClient()
        let phone = broker.makeClient()

        let received = Locked(Data())
        phone.setOnMessage { _, payload in
            if let m = try? Message.decode(payload), m.kind == .data {
                received.withValue { $0.append(m.data) }
            }
        }
        try await agent.connect(clientID: "agent-loopback", keepAlive: 30)
        try await phone.connect(clientID: "phone-loopback", keepAlive: 30)
        try await phone.subscribe(outTopic)

        let pty = try PTY(path: command[0], arguments: Array(command.dropFirst()))
        defer { pty.close() }
        // The read is blocking, so it runs on a detached thread-backed task.
        let frames: [Data] = await Task.detached {
            var out: [Data] = []
            var seq: UInt64 = 0
            while true {
                let chunk = pty.read()
                if chunk.isEmpty { break }
                seq += 1
                var m = Message(kind: .data)
                m.seq = seq
                m.data = chunk
                out.append(m.encode())
            }
            pty.wait()
            return out
        }.value
        for f in frames { try await agent.publish(outTopic, f) }
        return received.value
    }
}

/// Minimal lock-protected box.
public final class Locked<T> {
    private let lock = NSLock()
    private var _value: T
    public init(_ value: T) { _value = value }
    public var value: T { lock.lock(); defer { lock.unlock() }; return _value }
    public func withValue(_ body: (inout T) -> Void) { lock.lock(); body(&_value); lock.unlock() }
}
#endif
