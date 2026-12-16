# Milestones

| Id | Name | Scope | Done when |
| --- | --- | --- | --- |
| M0 | Scaffold | Repo layout, Makefile, Swift package (`RemoteCore`, `AgentKit`, `remote-agent`), infra, docs and ADRs | `make build` and `make test` pass |
| M0.5 | Swift MQTT spike | Verify the chosen Swift MQTT library (`mqtt-nio` or `CocoaMQTT`) can connect directly to the AWS IoT Core endpoint (no CloudFront) with the custom authorizer, using either MQTT over TLS on port 443 with ALPN `mqtt` and a username and password, or a WebSocket handshake with custom headers. Record the result in ADR-002 | A Swift test client publishes and subscribes through the real endpoint, or a fallback WebSocket MQTT client is chosen. **Status: closed.** `mqtt-nio` 2.13.0 verified live on Linux and on macOS CI (TCP+ALPN, WebSocket, NIOTransportServices, good and bad token; [run 49614288334](https://github.com/ivanbarlog/remote/actions/runs/49614288334)). Not verified: iOS Simulator and a real iOS device have made no live connection, so the iOS choice stays provisional until M5. See `docs/spikes/m0.5-swift-mqtt.md` |
| M1 | Protocol, chunking, tests | Topic, chunk and message codecs in `RemoteCore` with unit tests, `testdata/protocol.json` as the spec | Swift tests pass on the vectors |
| M2 | Agent PTY loopback | `AgentKit` PTY, `SessionMachine` with seq/ack and replay, in-memory `FakeBroker`, agent runs a shell and a test client drives it | End-to-end test over the fake broker passes, including reconnect and replay. **Status: done.** `ReliableChannel`, `SessionLink`, `AgentSession`; see `docs/architecture.md` |
| M3 | IoT transport, CDK, authorizer | MQTT transport over IoT Core (library from M0.5), CDK stack, pairing authorizer, scoped policies | Agent and a CLI test client talk through a real IoT endpoint |
| M4 | Pairing and E2E | QR pairing, Noise handshake on CryptoKit, Keychain key storage, rotation, revocation | Relay sees only ciphertext, revoked phone is refused |
| M5 | iOS app with SwiftTerm | SwiftUI app, SwiftTerm view, QR scanner, MQTT client, background handling | Phone runs `kiro-cli` in a live session |
| M6 | kiro-cli and tmux hardening | tmux attach and snapshot on resume, resize handling, soak tests, launchd service, logging without payloads | A session survives network loss and agent restart |
