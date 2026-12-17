// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import AgentKit
import Foundation
import RemoteCore

/// Settings from `login`, overridden by flags.
@MainActor
func settings() -> AgentConfig {
    let saved = try? AgentConfig.load(deviceID: options.deviceID, stateDirectory: stateDirectory)
    let endpoint = options.endpoint.isEmpty ? saved?.endpoint ?? "" : options.endpoint
    let authorizer = options.authorizer.isEmpty ? saved?.authorizer ?? "" : options.authorizer
    guard !endpoint.isEmpty, !authorizer.isEmpty else {
        fail("no endpoint and authorizer: run `remote-agent login` first or pass --endpoint and --authorizer")
    }
    var pairingURL = saved?.pairingURL
    if !options.pairingURL.isEmpty { pairingURL = httpsURL(options.pairingURL) }
    return AgentConfig(endpoint: endpoint, authorizer: authorizer, port: options.port ?? saved?.port ?? 443, pairingURL: pairingURL)
}

@MainActor
func httpsURL(_ raw: String) -> URL {
    let text = raw.hasSuffix("/") ? raw : raw + "/"
    guard let url = URL(string: text), url.scheme == "https", url.host != nil else { fail("--pairing-url must be an https URL") }
    return url
}

/// REMOTE_TOKEN, else the Keychain token saved by `login`.
@MainActor
func agentToken() -> String {
    if let token = ProcessInfo.processInfo.environment["REMOTE_TOKEN"], !token.isEmpty { return token }
    if let token = try? AgentConfig.readToken(deviceID: options.deviceID, stateDirectory: stateDirectory) { return token }
    fail("no token: run `remote-agent login` or set REMOTE_TOKEN")
}

@MainActor
func login() -> Never {
    let config = settings()
    var token = ProcessInfo.processInfo.environment["REMOTE_TOKEN"] ?? ""
    if token.isEmpty {
        if isatty(STDIN_FILENO) == 1 { FileHandle.standardError.write(Data("Agent token: ".utf8)) }
        token = (readLine(strippingNewline: true) ?? "").trimmingCharacters(in: .whitespaces)
    }
    guard !token.isEmpty else { fail("no token given on stdin or in REMOTE_TOKEN") }
    do {
        try config.save(deviceID: options.deviceID, stateDirectory: stateDirectory)
        try AgentConfig.writeToken(token, deviceID: options.deviceID, stateDirectory: stateDirectory)
    } catch {
        fail("cannot save settings: \(error)")
    }
    let place = ProcessInfo.processInfo.environment["REMOTE_KEY_FILE"] == "1" ? "a 0600 file (REMOTE_KEY_FILE)" : "the Keychain"
    print("saved settings for \(options.deviceID), and its token in \(place)")
    exit(0)
}

@MainActor
func listPhones() -> Never {
    for phone in identity.allowList.list {
        print("\(keyFingerprint(phone.publicKey))  \(phone.label)  paired \(ISO8601DateFormatter().string(from: phone.pairedAt))")
    }
    exit(0)
}

@MainActor
func revoke() async -> Never {
    guard let match = identity.allowList.list.first(where: { keyFingerprint($0.publicKey) == options.phone }) else {
        fail("no paired phone with fingerprint \(options.phone)")
    }
    do { try identity.allowList.revoke(publicKey: match.publicKey) } catch { fail("\(error)") }
    print("revoked \(options.phone). A running agent refuses its next handshake; an open session lasts until it reconnects.")
    guard let base = settings().pairingURL else {
        print("Its IoT token stays valid: no pairing URL is configured (login --pairing-url).")
        exit(0)
    }
    do {
        let count = try await HTTPPairingClient().revoke(pairingURL: base, agentToken: agentToken(), phoneKey: match.publicKey)
        print("revoked \(count) IoT token(s); IoT closes an open connection within 5 minutes.")
    } catch {
        fail("phone removed locally, but revoking its IoT token failed: \(error)")
    }
    exit(0)
}

@MainActor
func pair() async throws {
    let config = settings()
    let code = PairingCode(
        host: config.endpoint, authorizer: config.authorizer, deviceID: options.deviceID,
        agentKey: identity.key.publicKey, secret: try identity.allowList.makeOffer(), pairingURL: config.pairingURL,
        sessionID: options.sessionID.isEmpty ? nil : options.sessionID)
    if config.pairingURL != nil {
        do { try await HTTPPairingClient().offer(code: code, agentToken: agentToken()) } catch {
            fail("cannot register the pairing offer: \(error)")
        }
    }
    if options.json {
        let expires = ISO8601DateFormatter().string(from: Date().addingTimeInterval(AllowList.offerLifetime))
        let output: [String: String] = ["uri": code.uri, "expiresAt": expires]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8))
        return
    }
    // Written unbuffered so the code appears at once when stdout is a file or a pipe.
    FileHandle.standardOutput.write(Data("Pairing code (valid for \(Int(AllowList.offerLifetime / 60)) minutes, one use):\n\(code.uri)\n".utf8))
    if config.pairingURL == nil {
        FileHandle.standardOutput.write(Data("No pairing URL is configured, so the phone also needs a token out of band.\n".utf8))
    }
}

/// IoT Core messaging in eu-central-1, first billion messages a month (AWS price list). Connection minutes
/// ($0.096 per million) are left out: they are well under a cent a month per device.
let pricePerMillionMessages = 1.20

@MainActor
func showStats() {
    let rows = StatsLog.all(stateDirectory: stateDirectory, deviceID: options.deviceID)
    guard !rows.isEmpty else {
        print("no stats yet for \(options.deviceID). A running agent writes them once a minute.")
        return
    }
    func megabytes(_ bytes: Int) -> String { String(format: "%.2f MB", Double(bytes) / 1_048_576) }
    print("day         session           out msgs   in msgs    out        in         billed   probes  connects")
    var month: [String: Int] = [:]
    for row in rows {
        let stats = row.stats
        let billed = stats.billedOut + stats.billedIn
        month[String(row.day.prefix(7)), default: 0] += billed
        print([
            row.day, row.session.padding(toLength: 16, withPad: " ", startingAt: 0),
            String(stats.publishesOut).padding(toLength: 9, withPad: " ", startingAt: 0),
            String(stats.messagesIn).padding(toLength: 9, withPad: " ", startingAt: 0),
            megabytes(stats.bytesOut).padding(toLength: 10, withPad: " ", startingAt: 0),
            megabytes(stats.bytesIn).padding(toLength: 10, withPad: " ", startingAt: 0),
            String(billed).padding(toLength: 8, withPad: " ", startingAt: 0),
            String(stats.probes).padding(toLength: 7, withPad: " ", startingAt: 0),
            String(stats.connects),
        ].joined(separator: "  "))
    }
    for (key, billed) in month.sorted(by: { $0.key < $1.key }) {
        print("\(key): \(billed) billed messages, about $\(String(format: "%.4f", Double(billed) * pricePerMillionMessages / 1e6))")
    }
    print("Counts this Mac's side only. The phone's messages are counted here as they arrive; IoT bills each one twice")
    print("(publish in, delivery out), so the AWS bill is about twice the billed column.")
}

@MainActor
func service() -> Never {
    guard Topic.isSafeID(options.sessionID) else { fail("--session is required and must match [A-Za-z0-9_-]{1,128}") }
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath().path
    let tmux = options.noTmux ? nil : options.tmux ?? Tmux.find()
    let custom = ProcessInfo.processInfo.environment["REMOTE_STATE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    let agent = LaunchAgent(
        deviceID: options.deviceID, sessionID: options.sessionID, executable: executable, tmux: tmux,
        program: options.program, directory: options.directory, stateDirectory: custom)
    switch options.subcommand {
    case "install":
        _ = settings()
        _ = agentToken()
        if tmux == nil { print("tmux not found: the session will not survive an agent restart (install tmux or pass --tmux).") }
        do { try agent.install() } catch { fail("cannot install the service: \(error)") }
        print("installed \(agent.label)\n  plist: \(agent.plistURL.path)\n  log:   \(agent.logURL.path)")
    case "uninstall":
        do { try agent.uninstall() } catch { fail("cannot uninstall: \(error)") }
        if options.end, let tmux, let server = try? Tmux(executable: tmux, stateDirectory: stateDirectory) {
            server.killSession(options.sessionID)
            print("uninstalled \(agent.label) and ended tmux session \(Tmux.sessionName(options.sessionID)).")
        } else {
            print("uninstalled \(agent.label). The tmux session keeps running until you end it.")
        }
    default:
        print("\(agent.label): \(agent.isLoaded ? "loaded" : "not loaded")\n  log: \(agent.logURL.path)")
    }
    exit(0)
}
#endif
