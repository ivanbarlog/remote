// remote-client is the CLI test client: it attaches the local terminal to a remote-agent session.
//
//   remote-client --pair 'remote://pair?...' --session ID     first time: pairs, redeems and stores an IoT token
//   remote-client --device-id ID --session ID                   later: uses the stored pairing and token
//
// REMOTE_TOKEN overrides the stored token. A code without a pairing URL needs REMOTE_TOKEN.
//
// The client's key and pairings live in $REMOTE_CLIENT_DIR (default ~/.config/remote-client), mode 0600.
// Stdin is put in raw mode, so Ctrl-C goes to the remote command. Exit with the remote command or Ctrl-].
import CPty
import Foundation
import RemoteCore

import Darwin

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("remote-client: \(message)\n".utf8))
    exit(1)
}

var deviceID = ""
var sessionID = ""
var endpoint = ""
var authorizer = ""
var port = 443
var pairURI = ""
var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    func value() -> String {
        guard let next = args.popFirst() else { fail("\(arg) needs a value") }
        return next
    }
    switch arg {
    case "--pair": pairURI = value()
    case "--device-id": deviceID = value()
    case "--session": sessionID = value()
    case "--endpoint": endpoint = value()
    case "--authorizer": authorizer = value()
    case "--port":
        guard let parsed = Int(value()), (1...65535).contains(parsed) else { fail("--port must be 1-65535") }
        port = parsed
    default: fail("unknown argument \(arg)")
    }
}
let stateDirectory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["REMOTE_CLIENT_DIR"]
    ?? NSHomeDirectory() + "/.config/remote-client")
var pairingSecret = Data()
let pairing: PairingCode
do {
    if !pairURI.isEmpty {
        let code = try PairingCode(uri: pairURI)
        pairingSecret = code.secret
        // Stored without the secret, which is single use.
        var stored = code
        stored.secret = Data(count: 32)
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        FileManager.default.createFile(
            atPath: stateDirectory.appendingPathComponent("\(code.deviceID).pairing").path,
            contents: Data(stored.uri.utf8), attributes: [.posixPermissions: 0o600])
        pairing = code
    } else {
        guard Topic.isSafeID(deviceID) else { fail("--device-id or --pair is required") }
        guard let saved = FileManager.default.contents(atPath: stateDirectory.appendingPathComponent("\(deviceID).pairing").path) else {
            fail("not paired with \(deviceID); run with --pair first")
        }
        pairing = try PairingCode(uri: String(decoding: saved, as: UTF8.self))
    }
} catch {
    fail("bad pairing code: \(error)")
}
deviceID = pairing.deviceID
if endpoint.isEmpty { endpoint = pairing.host }
if authorizer.isEmpty { authorizer = pairing.authorizer }
guard Topic.isSafeID(sessionID) else { fail("--session is required") }
let clientKey: NoiseKeyPair
do { clientKey = try FileKeyStore(url: stateDirectory.appendingPathComponent("client.key")).loadOrCreate() } catch { fail("\(error)") }

let tokenFile = stateDirectory.appendingPathComponent("\(deviceID).token")
var token = ProcessInfo.processInfo.environment["REMOTE_TOKEN"] ?? ""
if token.isEmpty, !pairURI.isEmpty, pairing.pairingURL != nil {
    do {
        token = try await HTTPPairingClient().redeem(code: pairing, phoneKey: clientKey.publicKey)
        FileManager.default.createFile(atPath: tokenFile.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
    } catch {
        fail("cannot redeem the pairing code: \(error)")
    }
}
if token.isEmpty, let saved = FileManager.default.contents(atPath: tokenFile.path) { token = String(decoding: saved, as: UTF8.self) }
guard !token.isEmpty else { fail("no IoT token: set REMOTE_TOKEN or pair with a code that has a pairing URL") }

var original = termios()
let interactive = isatty(STDIN_FILENO) == 1
if interactive {
    tcgetattr(STDIN_FILENO, &original)
    var raw = original
    cfmakeraw(&raw)
    tcsetattr(STDIN_FILENO, TCSANOW, &raw)
}
func restoreAndExit(_ code: Int32) -> Never {
    if interactive { tcsetattr(STDIN_FILENO, TCSANOW, &original) }
    exit(code)
}

func terminalSize() -> (rows: UInt16, cols: UInt16) {
    var rows: UInt16 = 0
    var cols: UInt16 = 0
    if cpty_get_size(STDOUT_FILENO, &rows, &cols) == 0, rows > 0, cols > 0 { return (rows, cols) }
    return (24, 80)
}

let transport = MqttTransport(endpoint: MqttEndpoint(host: endpoint, port: port, authorizer: authorizer, token: { token }))
let link: SessionLink
do {
    link = try SessionLink(SessionLinkConfig(
        transport: transport, role: .phone, deviceID: deviceID, sessionID: sessionID, clientIDPrefix: "phone-\(deviceID)",
        security: SecureChannel(
            role: .phone, staticKey: clientKey, agentKey: pairing.agentKey, deviceID: deviceID, sessionID: sessionID,
            pairingPayload: pairingSecret)))
} catch {
    fail("\(error)")
}

link.onData = { bytes in FileHandle.standardOutput.write(bytes) }
link.onControl = { message in
    if message.kind == .close {
        if interactive { tcsetattr(STDIN_FILENO, TCSANOW, &original) }
        FileHandle.standardError.write(Data("\r\nremote-client: session closed (\(message.reason))\r\n".utf8))
        exit(0)
    }
}
link.onPeerHello = {
    let size = terminalSize()
    var resize = Message(kind: .resize)
    resize.rows = size.rows
    resize.cols = size.cols
    await link.sendControl(resize)
}
link.onRefused = { reason in
    if interactive { tcsetattr(STDIN_FILENO, TCSANOW, &original) }
    FileHandle.standardError.write(Data("\r\nremote-client: agent refused this client (\(reason))\r\n".utf8))
    exit(2)
}
link.onLostOutput = {
    // The agent's replay buffer overflowed. Ask it to repaint the whole screen (tmux refresh-client).
    var redraw = Message(kind: .signal)
    redraw.signal = "REDRAW"
    Task { await link.sendControl(redraw) }
}

signal(SIGWINCH, SIG_IGN)
let winch = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .main)
winch.setEventHandler {
    let size = terminalSize()
    var resize = Message(kind: .resize)
    resize.rows = size.rows
    resize.cols = size.cols
    Task { await link.sendControl(resize) }
}
winch.resume()

Task { await link.run() }

Task.detached {
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = read(STDIN_FILENO, &buffer, buffer.count)
        if count <= 0 { restoreAndExit(0) }
        let chunk = Data(buffer[0..<count])
        if chunk.contains(0x1D) { restoreAndExit(0) } // Ctrl-]
        await link.send(chunk)
    }
}

// Top-level code is async (it awaits the redeem), so it cannot call dispatchMain(). Suspend forever instead.
// The main queue keeps running on the main executor, and every exit path calls exit().
await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
