// remote-agent runs the Mac side of remote: a command on a PTY, reachable through AWS IoT Core,
// end-to-end encrypted with Noise IK. The token is read from REMOTE_TOKEN, never from arguments.
//
//   remote-agent pair    --device-id ID --endpoint HOST --authorizer NAME [--pairing-url URL]
//                        prints a one-time pairing code; with --pairing-url the phone can redeem its IoT token
//   remote-agent phones  --device-id ID                                     lists paired phones
//   remote-agent revoke  --device-id ID --phone FINGERPRINT [--pairing-url URL]
//                        removes a phone; with --pairing-url and REMOTE_TOKEN also revokes its IoT tokens
//   remote-agent run     --device-id ID --session ID --endpoint HOST --authorizer NAME [--port N] [-- command...]
//   remote-agent --device-id ID --loopback
//
// `pair` waits: the code is valid for 5 minutes while the agent also serves the session given with --session.
import AgentKit
import Foundation
import RemoteCore

let version = "0.0.0-dev"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("remote-agent: \(message)\n".utf8))
    exit(1)
}

func log(_ message: String) {
    FileHandle.standardError.write(Data("remote-agent: \(message)\n".utf8))
}

struct Options {
    var command = "run"
    var deviceID = ""
    var sessionID = ""
    var endpoint = ""
    var authorizer = ""
    var phone = ""
    var pairingURL = ""
    var port = 443
    var loopback = false
    var program: [String] = []
}

func parse(_ arguments: [String]) -> Options {
    var options = Options()
    var args = ArraySlice(arguments)
    if let first = args.first, ["pair", "phones", "revoke", "run"].contains(first) {
        options.command = first
        args = args.dropFirst()
    }
    while let arg = args.popFirst() {
        func value() -> String {
            guard let next = args.popFirst() else { fail("\(arg) needs a value") }
            return next
        }
        switch arg {
        case "--version":
            print(version)
            exit(0)
        case "--loopback": options.loopback = true
        case "--device-id": options.deviceID = value()
        case "--session": options.sessionID = value()
        case "--endpoint": options.endpoint = value()
        case "--authorizer": options.authorizer = value()
        case "--phone": options.phone = value()
        case "--pairing-url": options.pairingURL = value()
        case "--port":
            guard let parsed = Int(value()), (1...65535).contains(parsed) else { fail("--port must be 1-65535") }
            options.port = parsed
        case "--":
            options.program = Array(args)
            args.removeAll()
        default: fail("unknown argument \(arg)")
        }
    }
    return options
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

let identity: AgentIdentity
do { identity = try AgentIdentity.load(deviceID: options.deviceID) } catch { fail("cannot load identity: \(error)") }

switch options.command {
case "phones":
    for phone in identity.allowList.list {
        print("\(keyFingerprint(phone.publicKey))  \(phone.label)  paired \(ISO8601DateFormatter().string(from: phone.pairedAt))")
    }
    exit(0)
case "revoke":
    guard let match = identity.allowList.list.first(where: { keyFingerprint($0.publicKey) == options.phone }) else {
        fail("no paired phone with fingerprint \(options.phone)")
    }
    do { try identity.allowList.revoke(publicKey: match.publicKey) } catch { fail("\(error)") }
    print("revoked \(options.phone). A running agent refuses its next handshake; an open session lasts until it reconnects.")
    guard !options.pairingURL.isEmpty else {
        print("Its IoT token stays valid. Pass --pairing-url to revoke it too.")
        exit(0)
    }
    guard let base = URL(string: options.pairingURL.hasSuffix("/") ? options.pairingURL : options.pairingURL + "/"), base.scheme == "https" else {
        fail("--pairing-url must be an https URL")
    }
    guard let agentToken = ProcessInfo.processInfo.environment["REMOTE_TOKEN"], !agentToken.isEmpty else { fail("REMOTE_TOKEN is not set") }
    do {
        let count = try await HTTPPairingClient().revoke(pairingURL: base, agentToken: agentToken, phoneKey: match.publicKey)
        print("revoked \(count) IoT token(s); IoT closes an open connection within 5 minutes.")
    } catch {
        fail("phone removed locally, but revoking its IoT token failed: \(error)")
    }
    exit(0)
default:
    break
}

guard !options.endpoint.isEmpty, !options.authorizer.isEmpty else { fail("--endpoint and --authorizer are required") }
guard Topic.isSafeID(options.sessionID) else { fail("--session is required and must match [A-Za-z0-9_-]{1,128}") }
guard let token = ProcessInfo.processInfo.environment["REMOTE_TOKEN"], !token.isEmpty else { fail("REMOTE_TOKEN is not set") }

if options.command == "pair" {
    var pairingURL: URL?
    if !options.pairingURL.isEmpty {
        let raw = options.pairingURL.hasSuffix("/") ? options.pairingURL : options.pairingURL + "/"
        guard let url = URL(string: raw), url.scheme == "https" else { fail("--pairing-url must be an https URL") }
        pairingURL = url
    }
    let code = PairingCode(
        host: options.endpoint, authorizer: options.authorizer, deviceID: options.deviceID,
        agentKey: identity.key.publicKey, secret: identity.allowList.makeOffer(), pairingURL: pairingURL)
    if pairingURL != nil {
        do { try await HTTPPairingClient().offer(code: code, agentToken: token) } catch { fail("cannot register the pairing offer: \(error)") }
    }
    // Written unbuffered so the code appears at once when stdout is a file or a pipe.
    FileHandle.standardOutput.write(Data("Pairing code (valid for \(Int(AllowList.offerLifetime / 60)) minutes, one use):\n\(code.uri)\n".utf8))
}

let program = options.program.isEmpty ? [ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/sh"] : options.program
let allowList = identity.allowList
let security = SecureChannel(
    role: .agent, staticKey: identity.key, deviceID: options.deviceID, sessionID: options.sessionID,
    authorize: { phoneKey, payload in
        let known = allowList.list.contains { $0.publicKey == phoneKey }
        let allowed = allowList.authorize(phoneKey: phoneKey, payload: payload)
        if allowed && !known { log("paired phone \(keyFingerprint(phoneKey))") }
        if !allowed { log("refused phone \(keyFingerprint(phoneKey))") }
        return allowed
    })

do {
    let transport = MqttTransport(endpoint: MqttEndpoint(
        host: options.endpoint, port: options.port, authorizer: options.authorizer, token: { token }))
    let link = try SessionLink(SessionLinkConfig(
        transport: transport, role: .agent, deviceID: options.deviceID, sessionID: options.sessionID,
        clientIDPrefix: "agent-\(options.deviceID)", security: security))
    allowList.onRevoke = { key in Task { await link.dropPeer(key) } }
    let pty = try PTY(path: program[0], arguments: Array(program.dropFirst()))
    let status = await AgentSession(pty: pty, link: link).run()
    exit(status ?? 1)
} catch {
    fail("\(error)")
}
