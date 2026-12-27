# remote

Drive a terminal session running `kiro-cli` on your Mac from your iPhone, over AWS IoT Core MQTT, with end-to-end encryption.

A Swift agent on the Mac owns a PTY inside tmux and streams its bytes over MQTT. A Swift iOS app renders the stream with SwiftTerm and sends keystrokes back. Both use the same Swift package, `RemoteCore`. AWS IoT Core is only a relay: it never sees plaintext.

## Architecture

```mermaid
flowchart LR
    subgraph iPhone["iPhone (Swift app)"]
        direction TB
        I1["SwiftTerm view"]
        I2["RemoteCore (shared package)"]
        I3["MQTT client"]
        I1 --- I2 --- I3
    end
    subgraph AWS["AWS"]
        direction TB
        IOT["IoT Core MQTT broker"]
        AUTH["Custom authorizer Lambda"]
        IOT -.-> AUTH
    end
    subgraph Mac["Mac (Swift agent)"]
        direction TB
        M1["remote-agent"]
        M2["RemoteCore: session, chunk, proto, topic, crypto"]
        M3["AgentKit: PTY"]
        M4["tmux, kiro-cli"]
        M1 --- M2 --- M3 --- M4
    end
    iPhone <-->|"MQTT over WSS"| AWS
    AWS <-->|"MQTT over WSS"| Mac
```

Per-session topics: `remote/<deviceId>/<sessionId>/{out,in}`. Details in [docs/architecture.md](docs/architecture.md).

## Repository layout

| Path | Purpose |
| --- | --- |
| `swift/Sources/RemoteCore` | Shared package: protocol, chunking, topics, reconnect, seq/ack/replay, MQTT transport, Noise encryption, pairing |
| `swift/Sources/AgentKit` | Mac agent internals: PTY, agent session, identity |
| `swift/Sources/CPty` | C shim for `forkpty` and window size |
| `swift/Sources/remote-agent` | Mac agent CLI (`pair`, `run`, `phones`, `revoke`) |
| `swift/Sources/remote-client` | CLI test client that plays the phone |
| `ios/` | iOS app (SwiftUI, SwiftTerm), see [ios/README.md](ios/README.md) |
| `testdata/protocol.json` | Protocol spec (frames, chunks, topics) checked by the Swift tests, usable to verify other implementations |
| `infra/` | CDK stack and pairing authorizer (TypeScript, Bun) |
| `docs/` | Architecture, security, milestones, ADRs |

## Self-hosting

To run it on your own Mac and AWS account, follow [docs/self-hosting.md](docs/self-hosting.md). `cd infra && bun run
setup` deploys the stack and logs the agent in with one command.

## Quickstart

```
make build   # swift build, infra typecheck
make test    # swift test, bun test
make ios-build  # iOS app for the simulator (needs Xcode)
```

Requires Swift 5.9 or later (macOS for the agent, iOS for the app; the package is Apple-only) and Bun. Swift and infra targets are optional if the toolchain is missing.

## Running the agent on your Mac

Needs tmux (`brew install tmux`) so sessions outlive the agent. Build a release binary and keep it somewhere stable:

```
swift build -c release --package-path swift
cp swift/.build/release/remote-agent ~/.local/bin/

# Once: settings, and the agent token (from infra: bun run issue-token ... --role agent) into the Keychain.
remote-agent login --device-id mac1 --endpoint <iot endpoint> --authorizer remote-authorizer --pairing-url <PairingUrl>

# Keep a session alive while you are logged in (launchd). Default command: your login shell.
remote-agent service install --device-id mac1 --session main -- kiro-cli

# Pair a phone: prints a code valid for 5 minutes; the running service accepts it.
remote-agent pair --device-id mac1
```

The service logs to `~/Library/Logs/remote-agent/` (connection state and errors, never terminal content). The session
is a tmux session: `tmux -S "$HOME/Library/Application Support/remote/tmux.sock" attach -t remote-main` shows it on the
Mac. Stopping or restarting the agent leaves it running; `exit` in the session ends it. macOS asks once whether
`remote-agent` may read its Keychain item after each new build: choose Always Allow. `remote-agent --help` lists all
commands.

### Traffic stats

Each agent counts its own MQTT traffic (messages, bytes, IoT billing units of 5 KB, retransmit probes, connects) and
keeps daily totals on this Mac only, in `~/Library/Application Support/remote/stats/`. It also logs the last minute's
numbers to its log file. `remote-agent stats --device-id mac1` prints them per day and session with a cost estimate.

## Security model (summary)

- The agent and phone pair once by scanning a QR code shown by the agent. The QR carries a device id, a pairing secret, and the agent's public key.
- Payloads are encrypted end to end (Noise handshake on CryptoKit, see [ADR-004](docs/adr-004-e2e-encryption-and-pairing.md)). IoT Core sees only ciphertext and topic names.
- A custom authorizer issues per-device policies scoped to that device's topics and client ids.
- Full threat model: [docs/security.md](docs/security.md).

## Milestones

M0 scaffold, M0.5 Swift MQTT spike, M1 protocol and chunking, M2 PTY loopback, M3 IoT transport and CDK, M4 pairing and E2E, M5 iOS app, M6 hardening. See [docs/milestones.md](docs/milestones.md).

## Decisions

- [ADR-001 IoT Core transport](docs/adr-001-iot-core-transport.md)
- [ADR-002 Swift Mac agent](docs/adr-002-swift-mac-agent.md)
- [ADR-003 Terminal protocol](docs/adr-003-terminal-protocol.md)
- [ADR-004 E2E encryption and pairing](docs/adr-004-e2e-encryption-and-pairing.md)
- [ADR-005 iOS terminal renderer](docs/adr-005-ios-terminal-renderer.md)
- [ADR-006 Persistence via tmux](docs/adr-006-persistence-via-tmux.md)
- [ADR-007 Pairing transport](docs/adr-007-pairing-transport.md)

## Non-goals

- Multi-user sharing of one session.
- Android or web clients (the protocol allows them later).
- Replacing a full SSH workflow or file transfer.
- Running the agent on Linux or Windows in the first release (a Go agent would suit Linux, see ADR-002).

## Alternatives considered

- **Tailscale + SSH + tmux**: simplest and robust, but needs a VPN app on the phone and gives no custom UX or serverless relay.
- **mosh**: handles roaming well, but needs UDP reachability and an open port or VPN to the Mac.
- **tmux alone over SSH**: same reachability problem.

This project chooses IoT Core so the Mac makes only outbound connections and no inbound port or VPN is needed.

## Contributing (lite)

- Branch from `main`, keep commits small, prefix with `feat:`, `fix:`, `docs:`, `chore:`.
- Run `make build && make test` before committing.
- Record significant design decisions as an ADR in `docs/`.
- Do not use em dashes in docs.
