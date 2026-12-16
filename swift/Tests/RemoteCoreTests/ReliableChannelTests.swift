import XCTest
@testable import RemoteCore

final class ReliableChannelTests: XCTestCase {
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
        for text in ["a", "b", "c"] { _ = channel.send(Data(text.utf8)) }
        var hello = Message(kind: .hello)
        hello.lastSeq = 1
        let result = channel.receive(hello)
        XCTAssertEqual(result.outgoing.map(\.kind), [.hello, .data, .data])
        XCTAssertEqual(result.outgoing.dropFirst().map(\.seq), [2, 3])
        XCTAssertTrue(result.outgoing[0].caps.contains(ReliableChannel.replyCap))
        XCTAssertEqual(channel.replayFrames().map(\.seq), [2, 3])

        var reply = Message(kind: .hello)
        reply.lastSeq = 1
        reply.caps = [ReliableChannel.replyCap]
        XCTAssertEqual(channel.receive(reply).outgoing.map(\.kind), [.data, .data])
    }

    func testAckTrimsReplayBuffer() {
        let channel = ReliableChannel()
        for text in ["a", "b", "c"] { _ = channel.send(Data(text.utf8)) }
        var ack = Message(kind: .ack)
        ack.seq = 2
        _ = channel.receive(ack)
        XCTAssertEqual(channel.replayFrames().map(\.seq), [3])
        XCTAssertEqual(channel.unackedBytes, 1)
    }

    func testAckBeyondSentIsClamped() {
        let channel = ReliableChannel()
        _ = channel.send(Data("a".utf8))
        var hello = Message(kind: .hello)
        hello.lastSeq = 99
        _ = channel.receive(hello)
        XCTAssertEqual(channel.send(Data("b".utf8)).seq, 2)
    }

    func testReplayBufferIsBoundedAndReportsLostOutput() {
        let sender = ReliableChannel(replayLimit: 4)
        for text in ["aa", "bb", "cc", "dd"] { _ = sender.send(Data(text.utf8)) }
        XCTAssertEqual(sender.replayFrames().map(\.seq), [3, 4])

        let receiver = ReliableChannel()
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
}
