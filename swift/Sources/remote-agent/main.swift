// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
// remote-agent runs the Mac side of remote. See `remote-agent --help` and README.md.
import AgentKit
import Foundation
import RemoteCore

let version = "0.1.0"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("remote-agent: \(message)\n".utf8))
    exit(1)
}

/// Agent log line on stderr (the launchd log file). Never terminal content, keystrokes or tokens.
/// `log` for code outside the main actor.
func remoteLog(_ message: String) { log(message) }

func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("\(stamp) remote-agent: \(message)\n".utf8))
}

let options = parse(Array(CommandLine.arguments.dropFirst()))
guard Topic.isSafeID(options.deviceID) else { fail("--device-id is required and must match [A-Za-z0-9_-]{1,128}") }

if options.loopback {
    do {
        FileHandle.standardOutput.write(try await Loopback.run(deviceID: options.deviceID))
        exit(0)
    } catch {
        fail("\(error)")
    }
}

let stateDirectory = AgentIdentity.stateDirectory()

switch options.command {
case "login": login()
case "service": service()
default: break
}

let identity: AgentIdentity
do { identity = try AgentIdentity.load(deviceID: options.deviceID) } catch { fail("cannot load identity: \(error)") }

switch options.command {
case "phones":
    listPhones()
case "stats":
    showStats()
case "revoke":
    await revoke()
case "pair":
    try await pair()
    if options.sessionID.isEmpty || options.json { exit(0) }
    await serve()
default:
    await serve()
}
#endif
