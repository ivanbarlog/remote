// remote-agent runs the Mac side of remote. Only the loopback mode is wired so far,
// the IoT transport arrives in milestone M3.
import AgentKit
import Foundation
import RemoteCore

let version = "0.0.0-dev"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("remote-agent: \(message)\n".utf8))
    exit(1)
}

var deviceID = ""
var loopback = false
var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    switch arg {
    case "--version":
        print(version)
        exit(0)
    case "--loopback":
        loopback = true
    case "--device-id":
        guard let v = args.popFirst() else { fail("--device-id needs a value") }
        deviceID = v
    case "--endpoint":
        _ = args.popFirst() // unused until M3
    default:
        fail("unknown argument \(arg)")
    }
}

guard Topic.isSafeID(deviceID) else { fail("--device-id is required and must match [A-Za-z0-9_-]{1,128}") }
guard loopback else { fail("only --loopback is implemented so far") }

do {
    let output = try await Loopback.run(deviceID: deviceID)
    FileHandle.standardOutput.write(output)
} catch {
    fail("\(error)")
}
