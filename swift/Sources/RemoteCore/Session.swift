import Foundation

public enum SessionState: String, Equatable {
    case disconnected, connecting, connected, backoff, closed
}

/// Full-jitter backoff for the given 0-based retry count: `rand(0, min(30s, 1s * 2^n))`, floored at 1 s.
/// `random` must return a value in [0, 1).
public func backoffDelay(retry n: Int, random: () -> Double) -> TimeInterval {
    let ceiling = n < 6 ? min(SessionMachine.maxDelay, SessionMachine.baseDelay * Double(1 << n)) : SessionMachine.maxDelay
    return max(SessionMachine.baseDelay, random() * ceiling)
}

public struct SessionConfig {
    public var transport: Transport
    /// Combined with an attempt counter and a random suffix to form a fresh client id per attempt.
    public var clientIDPrefix: String
    /// MQTT keepalive in seconds. Values below 30 are raised to 30.
    public var keepAlive: TimeInterval
    /// A connection that lasts this long resets the backoff counter. Default 60 s.
    public var stableAfter: TimeInterval
    /// Returns a float in [0, 1).
    public var random: () -> Double
    /// Returns a random string for client ids.
    public var randomSuffix: () -> String
    /// Waits for the given seconds. Must throw when the task is cancelled. Injectable clock.
    public var sleep: (TimeInterval) async throws -> Void
    /// Called on every state change.
    public var onState: ((SessionState) -> Void)?
    /// Called after each successful connect. Subscribe here. A thrown error counts as a failed attempt.
    public var onConnected: ((_ clientID: String) async throws -> Void)?
    /// Called with the error of each failed attempt, for logging. A refused token shows up as the transport's
    /// connection-closed error, because IoT sends no CONNACK.
    public var onAttemptFailed: ((Error) -> Void)?

    public init(
        transport: Transport,
        clientIDPrefix: String,
        keepAlive: TimeInterval = 30,
        stableAfter: TimeInterval = 60,
        random: @escaping () -> Double = { Double.random(in: 0..<1) },
        randomSuffix: @escaping () -> String = { String(UInt32.random(in: .min ... .max), radix: 16) },
        sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) },
        onState: ((SessionState) -> Void)? = nil,
        onConnected: ((String) async throws -> Void)? = nil
    ) {
        self.transport = transport
        self.clientIDPrefix = clientIDPrefix
        self.keepAlive = keepAlive
        self.stableAfter = stableAfter
        self.random = random
        self.randomSuffix = randomSuffix
        self.sleep = sleep
        self.onState = onState
        self.onConnected = onConnected
    }
}

/// Reconnects a `Transport` with full-jitter backoff. Port of the BeeSolve client state machine:
/// one fresh transport connection and random client id per attempt, callbacks from older attempts are
/// ignored (attempt id guard), and the backoff counter resets after the connection has been stable
/// for `stableAfter` seconds or after `markHandshakeOK()`.
public final class SessionMachine {
    public static let baseDelay: TimeInterval = 1
    public static let maxDelay: TimeInterval = 30
    public static let minKeepAlive: TimeInterval = 30

    private let cfg: SessionConfig
    private let lock = NSLock()
    private var _state: SessionState = .disconnected
    private var _attempt = 0
    private var failures = 0

    public init(_ config: SessionConfig) {
        var c = config
        c.keepAlive = max(c.keepAlive, SessionMachine.minKeepAlive)
        cfg = c
    }

    public var state: SessionState { lock.lock(); defer { lock.unlock() }; return _state }
    public var attempt: Int { lock.lock(); defer { lock.unlock() }; return _attempt }

    /// Consecutive failures since the last backoff reset. Internal, for tests.
    var failureCount: Int { lock.lock(); defer { lock.unlock() }; return failures }

    /// Resets the backoff counter. Call it after a successful hello exchange.
    public func markHandshakeOK() { lock.lock(); failures = 0; lock.unlock() }

    // Synchronous helpers keep NSLock out of async functions.
    private func nextFailure() -> Int {
        lock.lock(); defer { lock.unlock() }
        failures += 1
        return failures - 1
    }

    private func nextAttempt() -> Int {
        lock.lock(); defer { lock.unlock() }
        _attempt += 1
        return _attempt
    }

    private func set(_ s: SessionState) {
        lock.lock(); _state = s; lock.unlock()
        cfg.onState?(s)
    }

    /// Connects and reconnects until the task is cancelled, then disconnects and returns.
    public func run() async {
        while !Task.isCancelled {
            set(.connecting)
            if let lost = await connect() {
                set(.connected)
                let stable = Task { [weak self] in
                    guard let self else { return }
                    try await self.cfg.sleep(self.cfg.stableAfter)
                    self.markHandshakeOK()
                }
                for await _ in lost { break }
                stable.cancel()
                if Task.isCancelled { break }
                set(.disconnected)
            }
            if Task.isCancelled { break }
            let n = nextFailure()
            set(.backoff)
            do { try await cfg.sleep(backoffDelay(retry: n, random: cfg.random)) } catch { break }
        }
        await cfg.transport.disconnect()
        set(.closed)
    }

    /// Returns a stream that yields once when this attempt's connection is lost, or nil if the attempt failed.
    private func connect() async -> AsyncStream<Void>? {
        let attempt = nextAttempt()
        let id = "\(cfg.clientIDPrefix)-\(attempt)-\(cfg.randomSuffix())"
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        cfg.transport.setOnConnectionLost { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); let current = self._attempt == attempt; self.lock.unlock()
            guard current else { return } // stale callback from an older attempt
            continuation.yield()
        }
        do {
            try await cfg.transport.connect(clientID: id, keepAlive: cfg.keepAlive)
            try await cfg.onConnected?(id)
        } catch {
            cfg.onAttemptFailed?(error)
            await cfg.transport.disconnect()
            return nil
        }
        return stream
    }
}
