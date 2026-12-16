// remote-agent runs the Mac side of remote: a command on a PTY, reachable through AWS IoT Core.
//
//   remote-agent --device-id ID --session ID --endpoint HOST --authorizer NAME [--port N] [-- command args...]
//   remote-agent --device-id ID --loopback
//
// The authorizer token is read from the REMOTE_TOKEN environment variable, never from arguments.
import AgentKit
import Foundation
import RemoteCore

let version = "0.0.0-dev"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("remote-agent: \(message)\n".utf8))
    exit(1)
}

var deviceID = ""
var sessionID = ""
var endpoint = ""
var authorizer = ""
var port = 443
var loopback = false
var command: [String] = []
var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    func value() -> String {
        guard let next = args.popFirst() else { fail("\(arg) needs a value") }
        return next
    }
    switch arg {
    case "--version":
        print(version)
        exit(0)
    case "--loopback": loopback = true
    case "--device-id": deviceID = value()
    case "--session": sessionID = value()
    case "--endpoint": endpoint = value()
    case "--authorizer": authorizer = value()
    case "--port":
        guard let parsed = Int(value()), (1...65535).contains(parsed) else { fail("--port must be 1-65535") }
        port = parsed
    case "--":
        command = Array(args)
        args.removeAll()
    default: fail("unknown argument \(arg)")
    }
}

guard Topic.isSafeID(deviceID) else { fail("--device-id is required and must match [A-Za-z0-9_-]{1,128}") }

if loopback {
    do {
        FileHandle.standardOutput.write(try await Loopback.run(deviceID: deviceID))
        exit(0)
    } catch {
        fail("\(error)")
    }
}

guard !endpoint.isEmpty, !authorizer.isEmpty else { fail("--endpoint and --authorizer are required unless --loopback is set") }
guard Topic.isSafeID(sessionID) else { fail("--session is required and must match [A-Za-z0-9_-]{1,128}") }
guard let token = ProcessInfo.processInfo.environment["REMOTE_TOKEN"], !token.isEmpty else {
    fail("REMOTE_TOKEN is not set")
}
if command.isEmpty { command = [ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/sh"] }

do {
    let transport = MqttTransport(endpoint: MqttEndpoint(host: endpoint, port: port, authorizer: authorizer, token: { token }))
    let link = try SessionLink(SessionLinkConfig(
        transport: transport, role: .agent, deviceID: deviceID, sessionID: sessionID, clientIDPrefix: "agent-\(deviceID)"))
    let pty = try PTY(path: command[0], arguments: Array(command.dropFirst()))
    let status = await AgentSession(pty: pty, link: link).run()
    exit(status ?? 1)
} catch {
    fail("\(error)")
}
