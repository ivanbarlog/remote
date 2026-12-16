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
    var program: [String] = []
}

let commands = ["login", "pair", "phones", "revoke", "run", "service"]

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
      pair    --device-id ID [--session ID [-- command...]]
              Prints a one-time pairing code (5 minutes). A running agent accepts it. With --session it also serves
              that session itself.
      run     --device-id ID --session ID [--tmux PATH | --no-tmux] [-- command...]
              Serves one session. The command (default $SHELL) runs in tmux session remote-<session>, which outlives
              the agent. Ctrl-C or SIGTERM detaches and leaves it running.
      service install|uninstall|status --device-id ID --session ID [-- command...]
              A launchd agent that keeps `run` alive while you are logged in.
      phones  --device-id ID
      revoke  --device-id ID --phone FINGERPRINT     removes the phone and revokes its IoT tokens

    Settings from `login` can be overridden with --endpoint, --authorizer, --pairing-url and --port. REMOTE_TOKEN
    overrides the Keychain token. State lives in ~/Library/Application Support/remote (REMOTE_STATE_DIR).
    """
