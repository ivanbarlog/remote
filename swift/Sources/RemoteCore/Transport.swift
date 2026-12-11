import Foundation

/// A connection to a topic-based message broker. The MQTT implementation arrives in milestone M3;
/// `FakeBroker` is an in-memory implementation for tests and the agent loopback mode.
public protocol Transport: AnyObject {
    /// Connects with the given client id. `keepAlive` is the MQTT keepalive in seconds.
    func connect(clientID: String, keepAlive: TimeInterval) async throws
    func subscribe(_ topic: String) async throws
    func unsubscribe(_ topic: String) async throws
    func publish(_ topic: String, _ payload: Data) async throws
    func disconnect() async
    /// Sets the handler for inbound messages. Set it before `connect`.
    func setOnMessage(_ handler: @escaping (_ topic: String, _ payload: Data) -> Void)
    /// Sets the handler called when an established connection drops without `disconnect`. Set it before `connect`.
    func setOnConnectionLost(_ handler: @escaping (_ error: Error) -> Void)
}

public enum TransportError: Error, Equatable {
    case notConnected, connectFailed, cancelled
}
