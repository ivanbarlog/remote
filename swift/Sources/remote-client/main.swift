// remote-client is the CLI test client: it attaches the local terminal to a remote-agent session.
//
//   REMOTE_TOKEN=... remote-client --device-id ID --session ID --endpoint HOST --authorizer NAME [--port N]
//
// Stdin is put in raw mode, so Ctrl-C goes to the remote command. Exit with the remote command or Ctrl-].
import CPty
import Foundation
import RemoteCore

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("remote-client: \(message)\n".utf8))
    exit(1)
}

var deviceID = ""
var sessionID = ""
var endpoint = ""
var authorizer = ""
var port = 443
var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    func value() -> String {
        guard let next = args.popFirst() else { fail("\(arg) needs a value") }
        return next
    }
    switch arg {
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
guard Topic.isSafeID(deviceID), Topic.isSafeID(sessionID), !endpoint.isEmpty, !authorizer.isEmpty else {
    fail("--device-id, --session, --endpoint and --authorizer are required")
}
guard let token = ProcessInfo.processInfo.environment["REMOTE_TOKEN"], !token.isEmpty else { fail("REMOTE_TOKEN is not set") }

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
        transport: transport, role: .phone, deviceID: deviceID, sessionID: sessionID, clientIDPrefix: "phone-\(deviceID)"))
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
link.onLostOutput = {
    FileHandle.standardError.write(Data("\r\nremote-client: output was lost while disconnected\r\n".utf8))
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

dispatchMain()
