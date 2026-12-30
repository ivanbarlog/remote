// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import AgentKit
import Foundation
import RemoteCore

/// Serves one session until the command ends (exit with its status) or SIGINT/SIGTERM (detach, exit 0).
@MainActor
func serve() async -> Never {
    guard Topic.isSafeID(options.sessionID) else { fail("--session is required and must match [A-Za-z0-9_-]{1,128}") }
    let config = settings()
    let token = agentToken()
    prepareEnvironment()
    let program = options.program.isEmpty ? [ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/sh"] : options.program

    var tmux: Tmux?
    if !options.noTmux {
        guard let executable = options.tmux ?? Tmux.find() else {
            fail("tmux not found. Install it (brew install tmux), pass --tmux PATH, or run with --no-tmux")
        }
        do { tmux = try Tmux(executable: executable, stateDirectory: stateDirectory) } catch { fail("tmux: \(error)") }
    }
    if let tmux, let problem = tmux.ensureSession(sessionID: options.sessionID, program: program, directory: options.directory) {
        fail(problem)
    }
    let command = tmux?.attachCommand(sessionID: options.sessionID, program: program, directory: options.directory) ?? program
    // Without tmux the PTY child inherits this directory.
    if tmux == nil, let directory = options.directory { FileManager.default.changeCurrentDirectoryPath(directory) }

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

    let session: AgentSession
    let linkForStats: SessionLink
    do {
        let transport = MqttTransport(endpoint: MqttEndpoint(
            host: config.endpoint, port: config.port, authorizer: config.authorizer, token: { token }))
        let link = try SessionLink(SessionLinkConfig(
            transport: transport, role: .agent, deviceID: options.deviceID, sessionID: options.sessionID,
            clientIDPrefix: "agent-\(options.deviceID)", security: security,
            session: { config in
                var config = config
                config.onAttemptFailed = { error in log("connect failed: \(error) (a refused token or device id closes without CONNACK)") }
                return config
            }))
        linkForStats = link
        allowList.onRevoke = { key in Task { await link.dropPeer(key) } }
        link.onState = { state in log("connection \(state.rawValue)") }
        let pty = try PTY(path: command[0], arguments: Array(command.dropFirst()))
        let terminal = pty.terminalName
        session = AgentSession(pty: pty, link: link, onRedraw: {
            guard let tmux, let terminal else { return }
            tmux.redraw(terminal: terminal)
        }, inputFilter: tmux == nil ? nil : TerminalReplies.strip)
    } catch {
        fail("\(error)")
    }

    log("serving session \(options.sessionID) for \(options.deviceID)\(tmux == nil ? " without tmux" : " in tmux session \(Tmux.sessionName(options.sessionID))")")
    let task = Task { await session.run() }
    let stats = StatsRecorder(link: linkForStats, log: StatsLog(
        stateDirectory: stateDirectory, deviceID: options.deviceID, sessionID: options.sessionID))
    let recorder = Task { await stats.everyMinute() }
    // `revoke` runs in another process and edits the file. An established session is not checked again, so look here.
    let revocations = Task {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let key = security.peerKey, !allowList.list.contains(where: { $0.publicKey == key }) else { continue }
            log("phone \(keyFingerprint(key)) is no longer listed, closing its session")
            await linkForStats.dropPeer(key)
        }
    }
    let stop: (Int32) -> Void = { signal in
        log("signal \(signal): detaching, the tmux session keeps running")
        task.cancel()
    }
    let sources = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { stop(number) }
        source.resume()
        return source
    }
    let status = await task.value
    sources.forEach { $0.cancel() }
    recorder.cancel()
    revocations.cancel()
    stats.flush()
    if let status {
        log("command exited with status \(status)")
        exit(status)
    }
    exit(0)
}

/// Writes the link's traffic to the daily stats file and the log once a minute (debugging and cost tuning).
final class StatsRecorder: @unchecked Sendable {
    private let link: SessionLink
    private let log: StatsLog
    private let lock = NSLock()
    private var written = LinkStats()

    init(link: SessionLink, log: StatsLog) {
        self.link = link
        self.log = log
    }

    func everyMinute() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            flush()
        }
    }

    func flush() {
        lock.lock(); defer { lock.unlock() }
        let current = link.stats
        let delta = current - written
        guard delta != LinkStats() else { return }
        do {
            try log.add(delta)
            written = current
        } catch {
            remoteLog("cannot write stats: \(error)")
            return
        }
        remoteLog("traffic last interval: out \(delta.publishesOut) msgs \(delta.bytesOut) B, in \(delta.messagesIn) msgs "
            + "\(delta.bytesIn) B, billed \(delta.billedOut + delta.billedIn), probes \(delta.probes), "
            + "failed \(delta.failedPublishes), connects \(delta.connects)")
    }
}

/// launchd starts the agent with almost no environment. tmux refuses to run without TERM ("terminal does not support
/// clear"), and programs need a UTF-8 locale and the user's shell. The phone renders with SwiftTerm, an xterm.
@MainActor
func prepareEnvironment() {
    setenv("TERM", "xterm-256color", 1)
    let environment = ProcessInfo.processInfo.environment
    if environment["LANG"] == nil, environment["LC_ALL"] == nil { setenv("LANG", "en_US.UTF-8", 1) }
    if environment["SHELL"] == nil, let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
        setenv("SHELL", String(cString: shell), 1)
    }
}
#endif
