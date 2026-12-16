import Foundation

/// Sequence numbers, acks and replay for one peer, without any I/O. Thread safe.
///
/// Only `data` frames are sequenced (seq starts at 1). `resize`, `signal` and `close` carry seq 0 and are
/// not replayed. The phone re-sends its viewport size after each `hello`.
///
/// `hello` carries the receiver's highest contiguous seq in `lastSeq` and the lowest seq the sender can
/// still replay in `seq` (0 means unspecified). A hello with the reserved capability `hello-reply` is
/// itself an answer and is never answered, so two peers cannot loop.
public final class ReliableChannel {
    public static let replyCap = "hello-reply"
    public static let defaultReplayLimit = 1024 * 1024

    public struct Received {
        /// Payloads of `data` frames accepted in order.
        public var payloads: [Data] = []
        /// Non-data frames (`resize`, `signal`, `close`) for the application.
        public var control: [Message] = []
        /// Frames to send to the peer, in order.
        public var outgoing: [Message] = []
        /// True when the peer could not replay everything we missed. Output was lost and the
        /// application should request a snapshot.
        public var lostOutput = false
        /// True when the frame was a `hello` from the peer. The peer is subscribed and listening.
        public var peerHello = false
    }

    private let lock = NSLock()
    private let replayLimit: Int
    private let ackEvery: Int
    private let caps: [String]

    private var nextSeq: UInt64 = 1
    private var buffer: [Message] = []
    private var bufferBytes = 0

    private var lastReceived: UInt64 = 0
    private var lastAcked: UInt64 = 0
    private var unackedCount = 0
    private var resyncPending = false

    /// - Parameters:
    ///   - replayLimit: maximum bytes of unacked `data` kept for replay.
    ///   - ackEvery: send an ack after this many accepted frames. `pendingAck()` covers the idle case.
    public init(replayLimit: Int = defaultReplayLimit, ackEvery: Int = 16, caps: [String] = []) {
        self.replayLimit = replayLimit
        self.ackEvery = max(1, ackEvery)
        self.caps = caps
    }

    public var lastReceivedSeq: UInt64 { lock.lock(); defer { lock.unlock() }; return lastReceived }
    public var unackedBytes: Int { lock.lock(); defer { lock.unlock() }; return bufferBytes }

    /// Assigns the next seq to `bytes`, keeps the frame for replay and returns it.
    public func send(_ bytes: Data) -> Message {
        lock.lock(); defer { lock.unlock() }
        var message = Message(kind: .data)
        message.seq = nextSeq
        message.data = bytes
        nextSeq += 1
        buffer.append(message)
        bufferBytes += bytes.count
        while bufferBytes > replayLimit, buffer.count > 1 {
            bufferBytes -= buffer.removeFirst().data.count
        }
        return message
    }

    public func makeHello(reply: Bool = false) -> Message {
        lock.lock(); defer { lock.unlock() }
        return hello(reply: reply)
    }

    /// The ack to send when the peer is idle, or nil when everything received is already acked.
    public func pendingAck() -> Message? {
        lock.lock(); defer { lock.unlock() }
        return takeAck()
    }

    /// Frames still unacked by the peer, oldest first.
    public func replayFrames() -> [Message] {
        lock.lock(); defer { lock.unlock() }
        return buffer
    }

    public func receive(_ message: Message) -> Received {
        lock.lock(); defer { lock.unlock() }
        var result = Received()
        switch message.kind {
        case .data: receiveData(message, into: &result)
        case .hello: receiveHello(message, into: &result)
        case .ack: trim(through: message.seq)
        case .resize, .signal, .close: result.control.append(message)
        case .handshake, .sealed: break // handled by the security layer before this point
        }
        return result
    }

    private func receiveData(_ message: Message, into result: inout Received) {
        if message.seq <= lastReceived {
            if let ack = takeAck() { result.outgoing.append(ack) }
            return
        }
        guard message.seq == lastReceived + 1 else {
            if !resyncPending {
                resyncPending = true
                result.outgoing.append(hello(reply: true))
            }
            return
        }
        lastReceived = message.seq
        resyncPending = false
        unackedCount += 1
        result.payloads.append(message.data)
        if unackedCount >= ackEvery, let ack = takeAck() { result.outgoing.append(ack) }
    }

    private func receiveHello(_ message: Message, into result: inout Received) {
        result.peerHello = true
        trim(through: min(message.lastSeq, nextSeq - 1))
        if message.seq > lastReceived + 1 {
            lastReceived = message.seq - 1
            result.lostOutput = true
        }
        resyncPending = false
        if !message.caps.contains(ReliableChannel.replyCap) { result.outgoing.append(hello(reply: true)) }
        result.outgoing.append(contentsOf: buffer)
    }

    private func hello(reply: Bool) -> Message {
        var message = Message(kind: .hello)
        message.version = Message.version
        message.lastSeq = lastReceived
        message.seq = buffer.first?.seq ?? nextSeq
        message.caps = reply ? caps + [ReliableChannel.replyCap] : caps
        return message
    }

    private func takeAck() -> Message? {
        guard lastReceived > lastAcked else { return nil }
        lastAcked = lastReceived
        unackedCount = 0
        var message = Message(kind: .ack)
        message.seq = lastReceived
        return message
    }

    private func trim(through seq: UInt64) {
        while let first = buffer.first, first.seq <= seq {
            bufferBytes -= first.data.count
            buffer.removeFirst()
        }
    }
}
