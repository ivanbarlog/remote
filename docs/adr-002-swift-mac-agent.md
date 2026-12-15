# ADR-002: Swift for the Mac agent

## Status

Accepted. Supersedes the earlier decision to write the agent in Go.

## Context

The agent must run as a background process on macOS, manage a PTY, speak MQTT, and handle crypto. The iOS app needs the same protocol, chunking, session state machine, and crypto. Writing the agent in Go meant implementing all of that twice and keeping the two copies in sync with shared test vectors.

## Decision

Write the agent in Swift and share one Swift package, `RemoteCore` (in `swift/`), between the agent and the iOS app.

- `RemoteCore`: message codec, topic scheme, chunking, the session state machine (a port of the BeeSolve client), the `Transport` protocol with an in-memory `FakeBroker`, and later the crypto (CryptoKit Curve25519, ChaChaPoly, HKDF, with Keychain key storage on Apple platforms).
- `AgentKit`: PTY (`forkpty` through a small C shim) and the loopback mode.
- `remote-agent`: macOS executable on top of `AgentKit` and `RemoteCore`.
- The iOS app is added later as another client of `RemoteCore`.
- `testdata/protocol.json` stays as the protocol spec. Swift tests check it, so another implementation (for example a Go or TypeScript client) can be verified against the same vectors.
- Infra stays TypeScript CDK in `infra/`.

## Consequences

- One implementation of protocol, chunking, session and crypto. A fix lands on both ends at once.
- The agent builds and tests with `swift test`. CI runs on macOS. The package also builds on Linux for development, with the PTY shim linking `libutil`.
- MQTT library: the M0.5 spike chose `mqtt-nio` (2.13.0) for both the agent and iOS, provisionally: a live connection is verified on Linux only. The Apple paths compile in macOS CI and the offline tests pass, but no live connection from Apple code has been made. It connected live to IoT Core in eu-central-1 on Linux over TLS on 443 with ALPN `mqtt` and over WebSocket with custom headers, using the custom authorizer. `CocoaMQTT` is rejected because its TCP path cannot set ALPN and it does not build on Linux. The Apple paths (NIOTransportServices, Network.framework) are not verified live until the `live-iot` CI job runs on macOS. See [the spike report](spikes/m0.5-swift-mqtt.md).
- The WebSocket fallback on `URLSessionWebSocketTask` is dropped, since it fails on Linux. mqtt-nio provides WebSocket itself if one is needed.
- Swift is a heavier toolchain than Go for headless hosts. Linux hosts would favour Go (single static binary, mature MQTT and PTY libraries). That is a non-goal for the first release, see the README.
- Rewrite cost: the Go packages (`pkg/topic`, `pkg/chunk`, `pkg/proto`, `pkg/transport`, `pkg/session`, `internal/pty`) are replaced by their Swift ports. They were scaffold size, so the cost is small now and grows with every milestone.
- Noise libraries are not needed in Swift. ADR-004 builds the handshake from CryptoKit primitives.

## Alternatives

- **Go agent**: single static binary, strong standard library, mature MQTT and PTY libraries, cross-platform. Rejected because the protocol, state machine and crypto would exist twice, and the Linux benefit is a non-goal.
- **TypeScript on Bun**: reuses BeeSolve code directly, but PTY support and a stable long-running native daemon are weaker.
- **Rust**: excellent, but slower to iterate for a personal project, and does not share code with iOS without FFI.
