import XCTest
@testable import RemoteCore

private final class Harness {
    private let lock = NSLock()
    var sleeps: [TimeInterval] = []
    var states: [SessionState] = []
    var ids: [String] = []
    func record<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
}

final class SessionTests: XCTestCase {
    private let stable: TimeInterval = 60

    /// Runs the machine until `stopAfter` backoff sleeps happened. Stable-timer sleeps (60 s) block until cancelled.
    private func run(_ broker: FakeBroker, _ h: Harness, stopAfter: Int, stableAfter: TimeInterval? = nil,
                     afterConnect: ((FakeTransport) -> Void)? = nil) async -> SessionMachine {
        let tr = broker.makeClient()
        var machine: SessionMachine!
        var task: Task<Void, Never>!
        var n = 0
        let stableSecs = stableAfter ?? stable
        machine = SessionMachine(SessionConfig(
            transport: tr, clientIDPrefix: "agent",
            stableAfter: stableSecs,
            random: { 0.999999 },
            randomSuffix: { n += 1; return "r\(n)" },
            sleep: { d in
                if d == stableSecs, stableAfter == nil || stableAfter == self.stable {
                    while !Task.isCancelled { try await Task.sleep(nanoseconds: 1_000_000) }
                    throw CancellationError()
                }
                let count = h.record { h.sleeps.append(d); return h.sleeps.count }
                if count >= stopAfter { task.cancel(); throw CancellationError() }
            },
            onState: { s in h.record { h.states.append(s) } },
            onConnected: { id in
                h.record { h.ids.append(id) }
                try await tr.subscribe("t")
                afterConnect?(tr)
            }))
        task = Task { await machine.run() }
        await task.value
        return machine
    }

    func testDelay() {
        let want: [TimeInterval] = [1, 2, 4, 8, 16, 30, 30, 30]
        for (n, w) in want.enumerated() {
            XCTAssertEqual(backoffDelay(retry: n, random: { 0.999999 }), w, accuracy: 0.001)
            XCTAssertEqual(backoffDelay(retry: n, random: { 0 }), 1)
        }
        XCTAssertLessThanOrEqual(backoffDelay(retry: 1000, random: { 0.999999 }), 30)
    }

    func testKeepAliveFloor() async throws {
        final class Spy: Transport {
            var keepAlive: TimeInterval = 0
            func connect(clientID: String, keepAlive: TimeInterval) async throws { self.keepAlive = keepAlive; throw TransportError.connectFailed }
            func subscribe(_ topic: String) async throws {}
            func unsubscribe(_ topic: String) async throws {}
            func publish(_ topic: String, _ payload: Data) async throws {}
            func disconnect() async {}
            func setOnMessage(_ handler: @escaping (String, Data) -> Void) {}
            func setOnConnectionLost(_ handler: @escaping (Error) -> Void) {}
        }
        let spy = Spy()
        var task: Task<Void, Never>!
        let m = SessionMachine(SessionConfig(transport: spy, clientIDPrefix: "a", keepAlive: 5, sleep: { _ in task.cancel(); throw CancellationError() }))
        task = Task { await m.run() }
        await task.value
        XCTAssertEqual(spy.keepAlive, 30)
    }

    func testBackoffOnConnectFailures() async {
        let b = FakeBroker()
        b.failNextConnects(100)
        let h = Harness()
        let m = await run(b, h, stopAfter: 7)
        XCTAssertEqual(m.state, .closed)
        XCTAssertEqual(h.sleeps.count, 7)
        for (s, w) in zip(h.sleeps, [1.0, 2, 4, 8, 16, 30, 30]) { XCTAssertEqual(s, w, accuracy: 0.001) }
    }

    func testReconnectUsesFreshClientID() async {
        let b = FakeBroker()
        let h = Harness()
        var drops = 0
        let m = await run(b, h, stopAfter: 3) { tr in
            drops += 1
            DispatchQueue.global().async { b.drop(clientID: tr.clientID) }
        }
        XCTAssertEqual(m.state, .closed)
        XCTAssertGreaterThanOrEqual(h.ids.count, 3)
        XCTAssertEqual(Set(h.ids).count, h.ids.count, "client ids must not repeat")
        XCTAssertTrue(h.ids[0].hasPrefix("agent-1-r"))
        XCTAssertTrue(h.ids[1].hasPrefix("agent-2-r"))
        XCTAssertEqual(h.states.first, .connecting)
        XCTAssertTrue(h.states.contains(.disconnected))
    }

    func testStaleLossIgnored() async throws {
        let b = FakeBroker()
        let tr = b.makeClient()
        var task: Task<Void, Never>!
        let connected = expectation(description: "second attempt connected")
        var ids: [String] = []
        let m = SessionMachine(SessionConfig(
            transport: tr, clientIDPrefix: "a", stableAfter: 60,
            random: { 0 }, randomSuffix: { "x" },
            sleep: { d in
                if d == 60 { while !Task.isCancelled { try await Task.sleep(nanoseconds: 1_000_000) }; throw CancellationError() }
            },
            onConnected: { id in
                ids.append(id)
                if ids.count == 2 { connected.fulfill() }
            }))
        task = Task { await m.run() }
        // Lose attempt 1, wait for attempt 2, then fire a stale loss for attempt 1: state must stay connected.
        try await waitFor { m.state == .connected }
        b.drop(clientID: ids[0])
        await fulfillment(of: [connected], timeout: 5)
        try await waitFor { m.state == .connected && m.attempt == 2 }
        // Drop of a client id that no longer exists changes nothing.
        b.drop(clientID: ids[0])
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(m.state, .connected)
        XCTAssertEqual(m.attempt, 2)
        task.cancel()
        await task.value
        XCTAssertEqual(m.state, .closed)
    }

    func testStableTimerResetsBackoff() async {
        let b = FakeBroker()
        let h = Harness()
        let tr = b.makeClient()
        var task: Task<Void, Never>!
        var calls = 0
        let m = SessionMachine(SessionConfig(
            transport: tr, clientIDPrefix: "a", stableAfter: 60,
            random: { 0.999999 }, randomSuffix: { "x" },
            sleep: { d in
                if d == 60 { return } // the connection counts as stable immediately
                let count = h.record { h.sleeps.append(d); return h.sleeps.count }
                if count >= 3 { task.cancel(); throw CancellationError() }
            },
            onConnected: { id in
                calls += 1
                let tr2 = tr
                DispatchQueue.global().async { b.drop(clientID: tr2.clientID) }
            }))
        task = Task { await m.run() }
        await task.value
        // Every connection was stable, so the delay never grows past the first step.
        XCTAssertEqual(h.sleeps, [1, 1, 1])
    }

    private func waitFor(_ cond: @escaping () -> Bool) async throws {
        for _ in 0..<500 {
            if cond() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("condition not reached")
    }
}
