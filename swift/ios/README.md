# iOS app (planned)

A SwiftUI app that renders the remote terminal with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) and talks to the agent through the `RemoteProtocol` package in `swift/`.

Planned pieces (milestone M5):

- Pairing screen that scans the QR code shown by the agent.
- Terminal view backed by SwiftTerm, fed by `data` frames and sending keystrokes as `data` frames on the `in` topic.
- MQTT over WebSocket client using the custom authorizer.
- Noise-based end-to-end encryption (see `docs/adr-004-e2e-encryption-and-pairing.md`).
- Reconnect state machine mirroring `pkg/session`.

The Xcode project is not created yet. `RemoteProtocol` is Foundation-only so it builds and tests on Linux and macOS.
