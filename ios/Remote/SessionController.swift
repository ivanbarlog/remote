import Foundation
import Observation
import RemoteCore

/// One terminal session to a Mac: MQTT transport, Noise encryption and seq/ack replay from RemoteCore.
///
/// `suspend()` stops the connection when the app leaves the foreground and `resume()` reconnects on return.
/// The same `SessionLink` is reused, so output produced in the meantime is replayed from the agent's buffer.
@MainActor
@Observable
final class SessionController {
    enum Status: Equatable {
        case idle, connecting, connected, reconnecting
        case closed(String)
        case refused(String)
        case failed(String)
    }

    private(set) var status: Status = .idle
    /// Set when output was lost while disconnected (the agent's replay buffer overflowed).
    private(set) var lostOutput = false

    let device: Device
    private let link: SessionLink
    private var task: Task<Void, Never>?
    private var size: (rows: UInt16, cols: UInt16) = (24, 80)
    private weak var surface: TerminalSurface?
    private let onPaired: () -> Void
    private var pendingInput = Data()
    /// Set on every (re)connection. The first hello after it asks the agent for a full screen.
    private var needsRedraw = true
    private var sender: Task<Void, Never>?

    init(device: Device, token: String, key: NoiseKeyPair, pairingSecret: Data?, onPaired: @escaping () -> Void) throws {
        self.device = device
        self.onPaired = onPaired
        let transport = MqttTransport(endpoint: MqttEndpoint(host: device.host, authorizer: device.authorizer, token: { token }))
        let security = SecureChannel(
            role: .phone, staticKey: key, agentKey: device.agentKey, deviceID: device.deviceID, sessionID: device.sessionID,
            pairingPayload: pairingSecret ?? Data())
        link = try SessionLink(SessionLinkConfig(
            transport: transport, role: .phone, deviceID: device.deviceID, sessionID: device.sessionID,
            clientIDPrefix: "phone-\(device.deviceID)", security: security))
        wire()
    }

    func attach(_ surface: TerminalSurface) {
        self.surface = surface
    }

    func resume() {
        guard task == nil, !isFinal else { return }
        status = .connecting
        task = Task { [link] in await link.run() }
    }

    func suspend() {
        task?.cancel()
        task = nil
        if !isFinal { status = .idle }
    }

    /// Sends input in order. Bytes typed while a publish is in flight are batched into the next frame, so a burst of
    /// keys costs one MQTT message instead of one each, without waiting for a timer.
    func send(_ bytes: Data) {
        pendingInput.append(bytes)
        guard sender == nil else { return }
        sender = Task { [weak self] in
            while let self, !self.pendingInput.isEmpty {
                let batch = self.pendingInput
                self.pendingInput.removeAll()
                await self.link.send(batch)
            }
            self?.sender = nil
        }
    }

    /// Text from the composer, then Enter, as one frame. Several lines go as a bracketed paste, so kiro-cli (or any
    /// program that enables bracketed paste) keeps them as one multi-line input instead of submitting the first line.
    /// tmux drops the paste markers for programs that did not ask for them, which then see typed lines.
    func sendText(_ text: String) {
        let body = text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        let payload = body.contains("\r") ? "\u{1B}[200~" + body + "\u{1B}[201~\r" : body + "\r"
        send(Data(payload.utf8))
    }

    func resize(rows: Int, cols: Int) {
        guard rows > 0, cols > 0, rows <= Int(UInt16.max), cols <= Int(UInt16.max) else { return }
        size = (UInt16(rows), UInt16(cols))
        sendSize()
    }

    private var isFinal: Bool {
        switch status {
        case .closed, .refused, .failed: return true
        default: return false
        }
    }

    private func sendSize() {
        var message = Message(kind: .resize)
        message.rows = size.rows
        message.cols = size.cols
        Task { [link] in await link.sendControl(message) }
    }

    /// SessionLink calls these from its own tasks, so each closure is `@Sendable` (not main-actor isolated) and hops
    /// to the main actor itself.
    private func wire() {
        link.onData = { @Sendable [weak self] bytes in
            Task { @MainActor in self?.surface?.feed(bytes) }
        }
        link.onControl = { @Sendable [weak self] message in
            guard message.kind == .close else { return }
            Task { @MainActor in self?.finish(.closed(message.reason)) }
        }
        link.onRefused = { @Sendable [weak self] reason in
            Task { @MainActor in self?.finish(.refused(reason)) }
        }
        link.onLostOutput = { @Sendable [weak self] in
            Task { @MainActor in self?.requestRedraw() }
        }
        link.onPeerHello = { @Sendable [weak self] in
            await self?.peerReady()
        }
        link.onState = { @Sendable [weak self] state in
            Task { @MainActor in self?.apply(state) }
        }
    }

    /// Output was lost (the agent's replay buffer overflowed). The agent repaints the whole screen through tmux.
    private func requestRedraw() {
        lostOutput = true
        var redraw = Message(kind: .signal)
        redraw.signal = "REDRAW"
        Task { [link] in await link.sendControl(redraw) }
    }

    /// The agent answered after a successful handshake: the pairing is done and the session is live.
    ///
    /// After a (re)connection the phone's screen may be stale or empty: the app was relaunched, the session view
    /// was reopened, or output was missed while the phone was locked. So it sends its size and then asks tmux to
    /// repaint, in that order, so the repaint has the phone's size.
    private func peerReady() {
        onPaired()
        var resize = Message(kind: .resize)
        resize.rows = size.rows
        resize.cols = size.cols
        let redraw = needsRedraw
        needsRedraw = false
        Task { [link] in
            await link.sendControl(resize)
            guard redraw else { return }
            var message = Message(kind: .signal)
            message.signal = "REDRAW"
            await link.sendControl(message)
        }
    }

    private func apply(_ state: SessionState) {
        guard !isFinal else { return }
        switch state {
        case .connected:
            if status != .connected { needsRedraw = true }
            status = .connected
        case .connecting: status = status == .idle ? .connecting : .reconnecting
        case .backoff, .disconnected: status = .reconnecting
        case .closed: break
        }
    }

    private func finish(_ final: Status) {
        status = final
        task?.cancel()
        task = nil
    }
}
