# iOS app (planned)

A SwiftUI app that renders the remote terminal with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) and talks to the agent through the `RemoteCore` package in `swift/`, the same package the Mac agent uses.

Planned pieces (milestone M5):

- Pairing screen that scans the QR code shown by the agent.
- Terminal view backed by SwiftTerm, fed by `data` frames and sending keystrokes as `data` frames on the `in` topic.
- MQTT over WebSocket client using the custom authorizer.
- End-to-end encryption from `RemoteCore` (CryptoKit, Keychain key storage, see `docs/adr-004-e2e-encryption-and-pairing.md`).
- Reconnect state machine from `RemoteCore` (`SessionMachine`).

The Xcode project is not created yet. `RemoteCore` has no UI dependencies, so it builds and tests on Linux and macOS.
