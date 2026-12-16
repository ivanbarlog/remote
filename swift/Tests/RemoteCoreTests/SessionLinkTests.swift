import XCTest
@testable import RemoteCore

private final class Sink {
    private let lock = NSLock()
    private var bytes = Data()
    private var lost = 0
    func append(_ data: Data) { lock.lock(); bytes.append(data); lock.unlock() }
    func markLost() { lock.lock(); lost += 1; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: bytes, as: UTF8.self) }
    var lostCount: Int { lock.lock(); defer { lock.unlock() }; return lost }
}

private final class Peer {
    let transport: FakeTransport
    let link: SessionLink
    let sink = Sink()
    var task: Task<Void, Never>?

    init(broker: FakeBroker, role: LinkRole, replayLimit: Int = ReliableChannel.defaultReplayLimit,
         maxChunkBytes: Int = Chunk.defaultMaxChunkBytes) throws {
        transport = broker.makeClient()
        link = try SessionLink(SessionLinkConfig(
            transport: transport, role: role, deviceID: "mac", sessionID: "s1",
            clientIDPrefix: role == .agent ? "agent" : "phone",
            replayLimit: replayLimit, ackEvery: 4, ackInterval: 0.02, maxChunkBytes: maxChunkBytes,
            session: { config in
                var config = config
                config.stableAfter = 1e6
                config.sleep = { seconds in
                    if seconds >= 1e6 {
                        while !Task.isCancelled { try await Task.sleep(nanoseconds: 1_000_000) }
                        throw CancellationError()
                    }
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
                return config
            }))
        link.onData = { [sink] bytes in sink.append(bytes) }
        link.onLostOutput = { [sink] in sink.markLost() }
    }

    func start() { task = Task { [link] in await link.run() } }
    func stop() async { task?.cancel(); await task?.value }
}

final class SessionLinkTests: XCTestCase {
    private func eventually(_ message: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), message)
    }

    private func connectedPair(_ broker: FakeBroker, agentReplayLimit: Int = ReliableChannel.defaultReplayLimit,
                               maxChunkBytes: Int = Chunk.defaultMaxChunkBytes) async throws -> (agent: Peer, phone: Peer) {
        let agent = try Peer(broker: broker, role: .agent, replayLimit: agentReplayLimit, maxChunkBytes: maxChunkBytes)
        let phone = try Peer(broker: broker, role: .phone, maxChunkBytes: maxChunkBytes)
        agent.start()
        phone.start()
        await eventually("both connected") { agent.link.state == .connected && phone.link.state == .connected }
        return (agent, phone)
    }

    func testDataFlowsBothWays() async throws {
        let (agent, phone) = try await connectedPair(FakeBroker())
        await agent.link.send(Data("output".utf8))
        await phone.link.send(Data("input".utf8))
        await eventually("delivered") { phone.sink.text == "output" && agent.sink.text == "input" }
        await agent.stop(); await phone.stop()
    }

    func testReconnectReplaysExactlyOnceInOrder() async throws {
        let broker = FakeBroker()
        let (agent, phone) = try await connectedPair(broker)
        await agent.link.send(Data("one ".utf8))
        await eventually("first delivered") { phone.sink.text == "one " }

        let phoneID = phone.transport.clientID
        broker.drop(clientID: phoneID)
        await eventually("phone left") { phone.link.state != .connected }
        await agent.link.send(Data("two ".utf8))
        await agent.link.send(Data("three ".utf8))
        await phone.link.send(Data("typed-offline".utf8))

        await eventually("phone back with a new client id") {
            phone.link.state == .connected && phone.transport.clientID != phoneID
        }
        await eventually("replayed") { phone.sink.text == "one two three " && agent.sink.text == "typed-offline" }
        await eventually("acked and buffers drained") { agent.link.unackedBytes == 0 && phone.link.unackedBytes == 0 }
        XCTAssertEqual(phone.sink.lostCount, 0)
        await agent.stop(); await phone.stop()
    }

    func testAgentDropReplaysPhoneInput() async throws {
        let broker = FakeBroker()
        let (agent, phone) = try await connectedPair(broker)
        let agentID = agent.transport.clientID
        broker.drop(clientID: agentID)
        await eventually("agent left") { agent.link.state != .connected }
        await phone.link.send(Data("while-agent-down".utf8))
        await eventually("agent back") { agent.link.state == .connected && agent.transport.clientID != agentID }
        await eventually("input arrived once") { agent.sink.text == "while-agent-down" }
        await agent.stop(); await phone.stop()
    }

    func testRepeatedDropsKeepStreamIntact() async throws {
        let broker = FakeBroker()
        let (agent, phone) = try await connectedPair(broker)
        var expected = ""
        for round in 0..<5 {
            let id = phone.transport.clientID
            broker.drop(clientID: id)
            let text = "round\(round) "
            expected += text
            await agent.link.send(Data(text.utf8))
            await eventually("reconnected \(round)") { phone.link.state == .connected && phone.transport.clientID != id }
        }
        await eventually("stream intact") { phone.sink.text == expected }
        await agent.stop(); await phone.stop()
    }

    func testLargeFrameIsChunkedAndReassembled() async throws {
        let (agent, phone) = try await connectedPair(FakeBroker(), maxChunkBytes: 1024)
        let big = String(repeating: "0123456789", count: 1000)
        await agent.link.send(Data(big.utf8))
        await eventually("reassembled") { phone.sink.text == big }
        await agent.stop(); await phone.stop()
    }

    func testReplayOverflowReportsLostOutputAndResumes() async throws {
        let broker = FakeBroker()
        let (agent, phone) = try await connectedPair(broker, agentReplayLimit: 8)
        await agent.link.send(Data("start ".utf8))
        await eventually("first delivered") { phone.sink.text == "start " }
        let id = phone.transport.clientID
        // Keep the phone offline until every frame is sent, so the buffer really overflows.
        broker.failNextConnects(1_000_000)
        broker.drop(clientID: id)
        await eventually("phone left") { phone.link.state != .connected }
        for text in ["aaaa", "bbbb", "cccc"] { await agent.link.send(Data(text.utf8)) }
        broker.failNextConnects(0)
        await eventually("phone back") { phone.link.state == .connected && phone.transport.clientID != id }
        await eventually("lost output reported") { phone.sink.lostCount == 1 }
        await eventually("tail replayed") { phone.sink.text == "start bbbbcccc" }
        await agent.link.send(Data(" after".utf8))
        await eventually("stream resumes") { phone.sink.text == "start bbbbcccc after" }
        await agent.stop(); await phone.stop()
    }

    func testLinkCanStopAndRunAgainWithReplay() async throws {
        let broker = FakeBroker()
        let (agent, phone) = try await connectedPair(broker)
        await agent.link.send(Data("one ".utf8))
        await eventually("first") { phone.sink.text == "one " }

        await phone.stop() // the app went to the background
        await eventually("phone gone") { !phone.transport.isConnected }
        await agent.link.send(Data("two ".utf8))
        await phone.link.send(Data("queued".utf8))

        phone.start() // back in the foreground, same link
        await eventually("reconnected") { phone.link.state == .connected }
        await eventually("replayed both ways") { phone.sink.text == "one two " && agent.sink.text == "queued" }
        await agent.link.send(Data("three".utf8))
        await eventually("live again") { phone.sink.text == "one two three" }
        await agent.stop(); await phone.stop()
    }
}
