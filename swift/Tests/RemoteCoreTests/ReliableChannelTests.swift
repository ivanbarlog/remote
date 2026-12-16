import XCTest
@testable import RemoteCore

final class ReliableChannelTests: XCTestCase {
    /// The hello exchange every real session starts with, so both sides know each other's epoch.
    private func introduce(_ a: ReliableChannel, _ b: ReliableChannel) {
        _ = a.receive(b.makeHello())
        _ = b.receive(a.makeHello())
        _ = a.receive(b.makeHello())
    }

    /// A hello from `from` that names `to`'s epoch, with the given numbers.
    private func hello(from: ReliableChannel, to: ReliableChannel, lastSeq: UInt64, reply: Bool = false) -> Message {
        var message = from.makeHello(reply: reply)
        message.lastSeq = lastSeq
        return message
    }

    private func data(_ text: String, seq: UInt64) -> Message {
        var message = Message(kind: .data)
        message.seq = seq
        message.data = Data(text.utf8)
        return message
    }

    func testSendAssignsIncreasingSeqFromOne() {
        let channel = ReliableChannel()
        XCTAssertEqual(channel.send(Data("a".utf8)).seq, 1)
        XCTAssertEqual(channel.send(Data("b".utf8)).seq, 2)
        XCTAssertEqual(channel.replayFrames().map(\.seq), [1, 2])
    }

    func testInOrderDeliveryAcksEveryN() {
        let channel = ReliableChannel(ackEvery: 2)
        let first = channel.receive(data("a", seq: 1))
        XCTAssertEqual(first.payloads, [Data("a".utf8)])
        XCTAssertTrue(first.outgoing.isEmpty)
        let second = channel.receive(data("b", seq: 2))
        XCTAssertEqual(second.outgoing.map(\.kind), [.ack])
        XCTAssertEqual(second.outgoing.first?.seq, 2)
        XCTAssertNil(channel.pendingAck())
    }

    func testPendingAckCoversIdle() {
        let channel = ReliableChannel(ackEvery: 100)
        _ = channel.receive(data("a", seq: 1))
        XCTAssertEqual(channel.pendingAck()?.seq, 1)
        XCTAssertNil(channel.pendingAck())
    }

    func testDuplicatesAreDropped() {
        let channel = ReliableChannel()
        _ = channel.receive(data("a", seq: 1))
        let again = channel.receive(data("a", seq: 1))
        XCTAssertTrue(again.payloads.isEmpty)
        XCTAssertEqual(channel.lastReceivedSeq, 1)
    }

    func testGapIsDroppedAndAsksForResyncOnce() {
        let channel = ReliableChannel()
        _ = channel.receive(data("a", seq: 1))
        let gap = channel.receive(data("c", seq: 3))
        XCTAssertTrue(gap.payloads.isEmpty)
        XCTAssertEqual(gap.outgoing.count, 1)
        XCTAssertEqual(gap.outgoing[0].kind, .hello)
        XCTAssertEqual(gap.outgoing[0].lastSeq, 1)
        XCTAssertTrue(gap.outgoing[0].caps.contains(ReliableChannel.replyCap))
        XCTAssertTrue(channel.receive(data("d", seq: 4)).outgoing.isEmpty)
        let fixed = channel.receive(data("b", seq: 2))
        XCTAssertEqual(fixed.payloads, [Data("b".utf8)])
        XCTAssertEqual(channel.receive(data("e", seq: 5)).payloads.count, 0)
    }

    func testHelloTrimsAndReplaysAndAnswersOnce() {
        let channel = ReliableChannel()
        let peer = ReliableChannel()
        introduce(channel, peer)
        for text in ["a", "b", "c"] { _ = channel.send(Data(text.utf8)) }
        let result = channel.receive(hello(from: peer, to: channel, lastSeq: 1))
        XCTAssertEqual(result.outgoing.map(\.kind), [.hello, .data, .data])
        XCTAssertEqual(result.outgoing.dropFirst().map(\.seq), [2, 3])
        XCTAssertTrue(result.outgoing[0].caps.contains(ReliableChannel.replyCap))
        XCTAssertEqual(channel.replayFrames().map(\.seq), [2, 3])

        XCTAssertEqual(channel.receive(hello(from: peer, to: channel, lastSeq: 1, reply: true)).outgoing.map(\.kind), [.data, .data])
    }

    func testAckTrimsReplayBuffer() {
        let channel = ReliableChannel()
        introduce(channel, ReliableChannel())
        for text in ["a", "b", "c"] { _ = channel.send(Data(text.utf8)) }
        var ack = Message(kind: .ack)
        ack.seq = 2
        _ = channel.receive(ack)
        XCTAssertEqual(channel.replayFrames().map(\.seq), [3])
        XCTAssertEqual(channel.unackedBytes, 1)
    }

    func testAckBeyondSentIsClamped() {
        let channel = ReliableChannel()
        let peer = ReliableChannel()
        introduce(channel, peer)
        _ = channel.send(Data("a".utf8))
        _ = channel.receive(hello(from: peer, to: channel, lastSeq: 99))
        XCTAssertEqual(channel.send(Data("b".utf8)).seq, 2)
    }

    func testReplayBufferIsBoundedAndReportsLostOutput() {
        let sender = ReliableChannel(replayLimit: 4)
        let receiver = ReliableChannel()
        introduce(receiver, sender)
        for text in ["aa", "bb", "cc", "dd"] { _ = sender.send(Data(text.utf8)) }
        XCTAssertEqual(sender.replayFrames().map(\.seq), [3, 4])

        _ = receiver.receive(data("aa", seq: 1))
        let helloFromSender = sender.makeHello()
        XCTAssertEqual(helloFromSender.seq, 3)
        let result = receiver.receive(helloFromSender)
        XCTAssertTrue(result.lostOutput)
        XCTAssertEqual(receiver.lastReceivedSeq, 2)
        XCTAssertEqual(receiver.receive(data("cc", seq: 3)).payloads, [Data("cc".utf8)])
    }

    func testControlFramesPassThrough() {
        let channel = ReliableChannel()
        var resize = Message(kind: .resize)
        resize.rows = 10
        resize.cols = 20
        XCTAssertEqual(channel.receive(resize).control, [resize])
    }

    func testHelloAnnouncesEpoch() {
        let channel = ReliableChannel()
        XCTAssertTrue(channel.makeHello().caps.contains("epoch=\(channel.epoch)"))
        XCTAssertNotEqual(ReliableChannel().epoch, channel.epoch)
    }

    func testRestartedPeerIsFollowedInsteadOfIgnored() {
        let phone = ReliableChannel()
        let oldAgent = ReliableChannel()
        _ = phone.receive(oldAgent.makeHello())
        for text in ["a", "b", "c"] { XCTAssertEqual(phone.receive(oldAgent.send(Data(text.utf8))).payloads.count, 1) }
        _ = phone.send(Data("typed-1".utf8))
        _ = phone.send(Data("typed-2".utf8))

        let newAgent = ReliableChannel()
        let result = phone.receive(newAgent.makeHello())
        XCTAssertTrue(result.peerRestarted)
        XCTAssertEqual(phone.lastReceivedSeq, 0)
        XCTAssertEqual(result.outgoing.filter { $0.kind == .data }.map(\.seq), [1, 2], "unacked input renumbered for the new agent")
        XCTAssertEqual(phone.receive(newAgent.send(Data("fresh".utf8))).payloads, [Data("fresh".utf8)], "seq 1 is not a duplicate")
        for frame in result.outgoing where frame.kind == .data {
            XCTAssertEqual(newAgent.receive(frame).payloads.count, 1)
        }
        XCTAssertEqual(phone.send(Data("next".utf8)).seq, 3)
    }

    func testSameEpochReconnectKeepsCounters() {
        let phone = ReliableChannel()
        let agent = ReliableChannel()
        _ = phone.receive(agent.makeHello())
        _ = phone.receive(agent.send(Data("a".utf8)))
        let again = phone.receive(agent.makeHello())
        XCTAssertFalse(again.peerRestarted)
        XCTAssertEqual(phone.lastReceivedSeq, 1)
    }

    /// The live failure: the phone's hello is built before it sees the new agent, so it carries the old agent's
    /// numbers. The new agent must not apply them.
    func testStaleHelloFromBeforeTheRestartIsNotApplied() {
        let phone = ReliableChannel()
        let oldAgent = ReliableChannel()
        _ = oldAgent.receive(phone.makeHello())
        _ = phone.receive(oldAgent.makeHello())
        for _ in 0..<30 { _ = phone.receive(oldAgent.send(Data("x".utf8))) }
        for _ in 0..<5 { _ = phone.send(Data("k".utf8)) }
        for frame in phone.replayFrames() { _ = oldAgent.receive(frame) }
        var ack = Message(kind: .ack)
        ack.seq = oldAgent.lastReceivedSeq
        _ = phone.receive(ack)
        _ = phone.send(Data("echo two\n".utf8)) // typed while the agent restarts

        let newAgent = ReliableChannel()
        for _ in 0..<10 { _ = newAgent.send(Data("redraw".utf8)) }
        let staleHello = phone.makeHello() // still about the old agent: lastSeq 30, seq 6
        let agentHello = newAgent.makeHello()

        let atAgent = newAgent.receive(staleHello)
        XCTAssertEqual(newAgent.replayFrames().count, 10, "the stale lastSeq must not trim the new agent's output")
        XCTAssertFalse(atAgent.lostOutput, "the stale seq must not look like lost input")

        let atPhone = phone.receive(agentHello)
        XCTAssertTrue(atPhone.peerRestarted)
        let input = atPhone.outgoing.filter { $0.kind == .data }
        XCTAssertEqual(input.map(\.seq), [1])
        XCTAssertEqual(newAgent.receive(input[0]).payloads, [Data("echo two\n".utf8)], "typed input reaches the new agent")
        for frame in atAgent.outgoing where frame.kind == .data {
            _ = phone.receive(frame)
        }
        XCTAssertEqual(phone.lastReceivedSeq, 10, "the new agent's output arrives in full")
    }

    func testAcksAreIgnoredUntilThePeerKnowsOurEpoch() {
        let phone = ReliableChannel()
        let newAgent = ReliableChannel()
        _ = newAgent.send(Data("a".utf8))
        _ = newAgent.send(Data("b".utf8))
        var stale = Message(kind: .ack)
        stale.seq = 40
        _ = newAgent.receive(stale)
        XCTAssertEqual(newAgent.replayFrames().count, 2)
        _ = newAgent.receive(phone.receive(newAgent.makeHello()).outgoing.first { $0.kind == .hello }!)
        var real = Message(kind: .ack)
        real.seq = 1
        _ = newAgent.receive(real)
        XCTAssertEqual(newAgent.replayFrames().map(\.seq), [2])
    }

    func testBothSidesLearnEachOtherWhenOneHelloIsLost() {
        let a = ReliableChannel()
        let b = ReliableChannel()
        _ = a.send(Data("from-a".utf8))
        _ = b.send(Data("from-b".utf8))
        // b's first hello is lost; only a's arrives.
        let atB = b.receive(a.makeHello())
        let reply = atB.outgoing.first { $0.kind == .hello }!
        let atA = a.receive(reply)
        // a learned b from a reply, so it says hello once more, and b learns that a knows its epoch.
        let again = atA.outgoing.filter { $0.kind == .hello }
        XCTAssertEqual(again.count, 1)
        XCTAssertFalse(again[0].caps.contains(ReliableChannel.replyCap))
        let atB2 = b.receive(again[0])
        XCTAssertTrue(atB2.outgoing.filter { $0.kind == .hello }.allSatisfy { $0.caps.contains(ReliableChannel.replyCap) }, "no loop")
        var ackFromA = Message(kind: .ack)
        ackFromA.seq = 1
        _ = b.receive(ackFromA)
        XCTAssertTrue(b.replayFrames().isEmpty, "b accepts acks once a knows its epoch")
    }
}
