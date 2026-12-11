# Milestones

| Id | Name | Scope | Done when |
| --- | --- | --- | --- |
| M0 | Scaffold | Repo layout, Makefile, placeholder packages for Go, Swift, infra, docs and ADRs | `make build` and `make test` pass |
| M1 | Protocol, chunking, tests | `pkg/topic`, `pkg/chunk`, `pkg/proto` with unit and fuzz tests, shared test vectors for Swift | Go and Swift agree on the vectors |
| M2 | Agent PTY loopback | `internal/pty`, `pkg/session`, in-memory fake broker, agent runs a shell and a test client drives it | End-to-end test over the fake broker passes, including reconnect and replay |
| M3 | IoT transport, CDK, authorizer | MQTT transport over IoT Core, CDK stack, pairing authorizer, scoped policies | Agent and a CLI test client talk through a real IoT endpoint |
| M4 | Pairing and E2E | QR pairing, Noise handshake, key storage, rotation, revocation | Relay sees only ciphertext, revoked phone is refused |
| M5 | iOS app with SwiftTerm | SwiftUI app, SwiftTerm view, QR scanner, MQTT client, background handling | Phone runs `kiro-cli` in a live session |
| M6 | kiro-cli and tmux hardening | tmux attach and snapshot on resume, resize handling, soak tests, launchd service, logging without payloads | A session survives network loss and agent restart |
