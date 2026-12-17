import Foundation

/// Sequence numbers, acks and replay for one peer, without any I/O. Thread safe.
///
/// Only `data` frames are sequenced (seq starts at 1). `resize`, `signal` and `close` carry seq 0 and are
/// not replayed. The phone re-sends its viewport size after each `hello`.
///
/// `hello` carries the receiver's highest contiguous seq in `lastSeq` and the lowest seq the sender can
/// still replay in `seq` (0 means unspecified). A hello with the reserved capability `hello-reply` is
/// itself an answer and is never answered, so two peers cannot loop.
///
/// Every channel has a random epoch, sent as the capability `epoch=<hex>`. A peer that restarts gets a new epoch.
/// When the peer's epoch changes, the receive counter starts over and unacked outgoing frames are renumbered from 1,
/// so both sides continue with the new peer instead of dropping its frames as duplicates. A hello also names the
/// peer epoch it answers (`peer=<hex>`). Its numbers, and later acks, apply only once the peer names our epoch.
public final class ReliableChannel {
    public static let replyCap = "hello-reply"
    public static let defaultReplayLimit = 1024 * 1024
    static let epochPrefix = "epoch="
    static let peerPrefix = "peer="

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
        /// True when the peer restarted (its epoch changed). Its earlier state is gone.
        public var peerRestarted = false
        /// True when the frame was a `hello` from the peer. The peer is subscribed and listening.
        public var peerHello = false
    }

    private let lock = NSLock()
    private let replayLimit: Int
    private let ackEvery: Int
    private let caps: [String]
    public let epoch: String
    private var peerEpoch: String?
    /// The peer has acknowledged our epoch, so its acks refer to our current numbering.
    private var peerKnowsUs = false

    private var nextSeq: UInt64 = 1
    private var buffer: [Message] = []
    private var bufferBytes = 0

    private var lastReceived: UInt64 = 0
    private var lastAcked: UInt64 = 0
    private var unackedCount = 0
    private var resyncPending = false

    /// MQTT QoS 0 may drop any frame, including the last one before a pause, an ack or a resync hello. Without a
    /// timer nothing would ever ask again and output would stall until the next reconnect. `probe()` asks again.
    private let probeAfter: TimeInterval
    private let now: () -> Date
    /// When unacked output was last acknowledged (or the buffer went from empty to non-empty).
    private var ackProgressAt = Date.distantPast
    private var lastProbeAt = Date.distantPast
    private var resyncSentAt = Date.distantPast
    /// Doubles after each unanswered probe, up to `maxProbeInterval`, so a peer that is away (a locked phone) costs a
    /// probe a minute, not one every few seconds. Anything from the peer resets it.
    private var probeInterval: TimeInterval
    public static let maxProbeInterval: TimeInterval = 60

    /// - Parameters:
    ///   - replayLimit: maximum bytes of unacked `data` kept for replay.
    ///   - ackEvery: send an ack after this many accepted frames. `pendingAck()` covers the idle case.
    ///   - probeAfter: seconds without ack progress (or without an answer to a resync) before `probe()` sends a hello.
    public init(replayLimit: Int = defaultReplayLimit, ackEvery: Int = 16, caps: [String] = [],
                probeAfter: TimeInterval = 3, now: @escaping () -> Date = Date.init) {
        self.replayLimit = replayLimit
        self.ackEvery = max(1, ackEvery)
        self.caps = caps
        self.probeAfter = probeAfter
        probeInterval = probeAfter
        self.now = now
        epoch = String(UInt64.random(in: .min ... .max), radix: 16)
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
        if buffer.isEmpty { ackProgressAt = now() }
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

    /// A hello to send when the peer has not acked our output for `probeAfter`, or has not answered our resync.
    /// The peer answers with its position and we replay what it lacks (see `receiveHello`); it replays to us too.
    /// Called on a timer. Returns nil when nothing is outstanding.
    public func probe() -> Message? {
        lock.lock(); defer { lock.unlock() }
        let time = now()
        if resyncPending, time.timeIntervalSince(resyncSentAt) >= probeInterval {
            resyncSentAt = time
            backOff()
            return hello(reply: false)
        }
        guard !buffer.isEmpty, time.timeIntervalSince(ackProgressAt) >= probeAfter,
              time.timeIntervalSince(lastProbeAt) >= probeInterval
        else { return nil }
        lastProbeAt = time
        backOff()
        return hello(reply: false)
    }

    /// Frames still unacked by the peer, oldest first.
    public func replayFrames() -> [Message] {
        lock.lock(); defer { lock.unlock() }
        return buffer
    }

    public func receive(_ message: Message) -> Received {
        lock.lock(); defer { lock.unlock() }
        probeInterval = probeAfter // the peer is there
        var result = Received()
        switch message.kind {
        case .data: receiveData(message, into: &result)
        case .hello: receiveHello(message, into: &result)
        case .ack: if peerKnowsUs { trim(through: min(message.seq, nextSeq - 1)) }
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
                resyncSentAt = now()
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
        let epoch = capValue(message, ReliableChannel.epochPrefix)
        var learnedEpoch = false
        if let epoch {
            if let known = peerEpoch, known != epoch {
                restartWithNewPeer()
                result.peerRestarted = true
            }
            learnedEpoch = peerEpoch != epoch
            peerEpoch = epoch
        }
        // A hello's numbers are about our seqs only if it names our epoch. A hello built before the peer saw us (for
        // example right after we restarted) still describes the previous process and must not touch our counters.
        // Peers without epochs (none are deployed) are trusted as before.
        let current = epoch == nil || capValue(message, ReliableChannel.peerPrefix) == self.epoch
        if current {
            peerKnowsUs = true
            trim(through: min(message.lastSeq, nextSeq - 1))
            if message.seq > lastReceived + 1 {
                lastReceived = message.seq - 1
                result.lostOutput = true
            }
        }
        resyncPending = false
        let isReply = message.caps.contains(ReliableChannel.replyCap)
        if !isReply {
            result.outgoing.append(hello(reply: true))
        } else if learnedEpoch || !current {
            // We learned the peer from its reply (our first hello did not reach it, or it predates our epoch), so it
            // does not know that we know it yet. One more hello fixes that; its answer is a reply, which ends it.
            result.outgoing.append(hello(reply: false))
        }
        result.outgoing.append(contentsOf: buffer)
    }

    private func backOff() {
        probeInterval = min(probeInterval * 2, ReliableChannel.maxProbeInterval)
    }

    private func capValue(_ message: Message, _ prefix: String) -> String? {
        message.caps.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    /// The peer is a new process. Nothing it received from us before counts, and it has sent us nothing yet.
    private func restartWithNewPeer() {
        lastReceived = 0
        lastAcked = 0
        peerKnowsUs = false
        unackedCount = 0
        resyncPending = false
        for index in buffer.indices { buffer[index].seq = UInt64(index + 1) }
        nextSeq = UInt64(buffer.count + 1)
    }

    private func hello(reply: Bool) -> Message {
        var message = Message(kind: .hello)
        message.version = Message.version
        message.lastSeq = lastReceived
        message.seq = buffer.first?.seq ?? nextSeq
        var announced = caps + [ReliableChannel.epochPrefix + epoch]
        if let peerEpoch { announced.append(ReliableChannel.peerPrefix + peerEpoch) }
        message.caps = reply ? announced + [ReliableChannel.replyCap] : announced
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
        var trimmed = false
        while let first = buffer.first, first.seq <= seq {
            bufferBytes -= first.data.count
            buffer.removeFirst()
            trimmed = true
        }
        if trimmed { ackProgressAt = now() }
    }
}
