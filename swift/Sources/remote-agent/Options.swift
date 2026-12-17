// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import Foundation

struct Options {
    var command = "run"
    var subcommand = ""
    var deviceID = ""
    var sessionID = ""
    var endpoint = ""
    var authorizer = ""
    var phone = ""
    var pairingURL = ""
    var port: Int?
    var loopback = false
    var tmux: String?
    var noTmux = false
    var directory: String?
    var json = false
    var end = false
    var program: [String] = []
}

let commands = ["login", "pair", "phones", "revoke", "run", "service", "stats"]

func parse(_ arguments: [String]) -> Options {
    var options = Options()
    var args = ArraySlice(arguments)
    if let first = args.first, commands.contains(first) {
        options.command = first
        args = args.dropFirst()
        if options.command == "service" {
            guard let sub = args.popFirst(), ["install", "uninstall", "status"].contains(sub) else {
                fail("service needs install, uninstall or status")
            }
            options.subcommand = sub
        }
    }
    while let arg = args.popFirst() {
        func value() -> String {
            guard let next = args.popFirst() else { fail("\(arg) needs a value") }
            return next
        }
        switch arg {
        case "--version", "-v":
            print(version)
            exit(0)
        case "--help", "-h":
            print(usage)
            exit(0)
        case "--loopback": options.loopback = true
        case "--device-id": options.deviceID = value()
        case "--session": options.sessionID = value()
        case "--endpoint": options.endpoint = value()
        case "--authorizer": options.authorizer = value()
        case "--phone": options.phone = value()
        case "--pairing-url": options.pairingURL = value()
        case "--tmux": options.tmux = value()
        case "--no-tmux": options.noTmux = true
        case "--json": options.json = true
        case "--end": options.end = true
        case "--cwd":
            let path = URL(fileURLWithPath: value()).standardizedFileURL.path
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                fail("--cwd must be an existing folder")
            }
            options.directory = path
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

let usage = """
    remote-agent: the Mac side of remote. Runs a command in tmux on a PTY, reachable from a paired phone through
    AWS IoT Core, end-to-end encrypted.

      login   --device-id ID --endpoint HOST --authorizer NAME [--pairing-url URL] [--port N]
              Saves the settings, and the token from stdin (or REMOTE_TOKEN) into the Keychain.
      pair    --device-id ID [--session ID [-- command...]] [--json]
              Prints a one-time pairing code (5 minutes). A running agent accepts it. With --session the code names
              that session and pair also serves it. --json prints {"uri", "expiresAt"} and serves nothing (for apps).
      run     --device-id ID --session ID [--cwd DIR] [--tmux PATH | --no-tmux] [-- command...]
              Serves one session. The command (default $SHELL) runs in tmux session remote-<session>, which outlives
              the agent, starting in DIR. Ctrl-C or SIGTERM detaches and leaves it running.
      service install|uninstall|status --device-id ID --session ID [--cwd DIR] [-- command...]
              A launchd agent that keeps `run` alive while you are logged in. `uninstall --end` also ends the tmux
              session and everything running in it.
      stats   --device-id ID     IoT traffic per day and session, from this Mac's own counters, with a cost estimate
      phones  --device-id ID
      revoke  --device-id ID --phone FINGERPRINT     removes the phone and revokes its IoT tokens

    Settings from `login` can be overridden with --endpoint, --authorizer, --pairing-url and --port. REMOTE_TOKEN
    overrides the Keychain token. State lives in ~/Library/Application Support/remote (REMOTE_STATE_DIR).
    """
#endif
