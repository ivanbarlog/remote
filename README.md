# remote

Drive a terminal session running `kiro-cli` on your Mac from your iPhone, over AWS IoT Core MQTT, with end-to-end encryption.

A Go agent on the Mac owns a PTY inside tmux and streams its bytes over MQTT. A Swift iOS app renders the stream with SwiftTerm and sends keystrokes back. AWS IoT Core is only a relay: it never sees plaintext.

## Architecture

```
 iPhone (Swift app)                AWS                       Mac (Go agent)
+------------------+        +----------------+        +------------------------+
| SwiftTerm view   |        |  IoT Core      |        | remote-agent           |
| RemoteProtocol   | <----> |  MQTT broker   | <----> |  session (seq/ack)     |
| Noise/E2E crypto |  MQTT  |  custom        |  MQTT  |  chunk, proto, topic   |
| MQTT client      |  / WSS |  authorizer    |  / WSS |  transport (MQTT)      |
+------------------+        +----------------+        |  internal/pty          |
                                                      |    tmux -> kiro-cli    |
                                                      +------------------------+
```

Per-session topics: `remote/<deviceId>/<sessionId>/{out,in,ctl}`. Details in [docs/architecture.md](docs/architecture.md).

## Repository layout

| Path | Purpose |
| --- | --- |
| `cmd/remote-agent` | Mac CLI entry point |
| `pkg/topic` | Topic scheme and id validation |
| `pkg/chunk` | Chunk envelope and bounded reassembly |
| `pkg/proto` | Message types and framing |
| `pkg/transport` | Transport interface and MQTT implementation |
| `pkg/session` | seq/ack, replay buffer, reconnect state machine |
| `internal/pty` | PTY and tmux handling (build-tagged per OS) |
| `swift/` | Swift package `RemoteProtocol` and iOS app notes |
| `infra/` | CDK stack and pairing authorizer (TypeScript, Bun) |
| `docs/` | Architecture, security, milestones, ADRs |

## Quickstart

```
make build   # go build, swift build, infra typecheck
make test    # go test ./..., swift test, bun test
```

Requires Go 1.25, Swift, and Bun. Swift and infra targets are optional if the toolchain is missing.

## Security model (summary)

- The agent and phone pair once by scanning a QR code shown by the agent. The QR carries a device id, a pairing secret, and the agent's public key.
- Payloads are encrypted end to end (Noise, see [ADR-004](docs/adr-004-e2e-encryption-and-pairing.md)). IoT Core sees only ciphertext and topic names.
- A custom authorizer issues per-device policies scoped to that device's topics and client ids.
- Full threat model: [docs/security.md](docs/security.md).

## Milestones

M0 scaffold, M1 protocol and chunking, M2 PTY loopback, M3 IoT transport and CDK, M4 pairing and E2E, M5 iOS app, M6 hardening. See [docs/milestones.md](docs/milestones.md).

## Decisions

- [ADR-001 IoT Core transport](docs/adr-001-iot-core-transport.md)
- [ADR-002 Go Mac agent](docs/adr-002-go-mac-agent.md)
- [ADR-003 Terminal protocol](docs/adr-003-terminal-protocol.md)
- [ADR-004 E2E encryption and pairing](docs/adr-004-e2e-encryption-and-pairing.md)
- [ADR-005 iOS terminal renderer](docs/adr-005-ios-terminal-renderer.md)
- [ADR-006 Persistence via tmux](docs/adr-006-persistence-via-tmux.md)

## Non-goals

- Multi-user sharing of one session.
- Android or web clients (the protocol allows them later).
- Replacing a full SSH workflow or file transfer.
- Running the agent on Linux or Windows in the first release.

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
