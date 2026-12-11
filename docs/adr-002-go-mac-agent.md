# ADR-002: Go for the Mac agent

## Status

Accepted

## Context

The agent must run as a background process on macOS, manage a PTY, speak MQTT, and handle crypto. It could be written in Swift (sharing code with the iOS app) or Go.

## Decision

Write the agent in Go as a single module `github.com/ivanbarlog/remote`. Put reusable protocol code in `pkg/` and platform code in `internal/pty` behind build tags, so the module builds and tests on Linux. Swift reimplements the wire protocol in `swift/` and shares test vectors with Go.

## Consequences

- Single static binary, easy to install and run under launchd.
- Strong standard library for concurrency, networking, and testing, and a good PTY story (`creack/pty` or direct `forkpty` via syscalls).
- Cross-compiles and tests on Linux CI.
- The protocol exists twice (Go and Swift), so shared test vectors are mandatory.
- Noise libraries exist in Go (`flynn/noise`) and need to be matched on iOS.

## Alternatives

- **Swift agent**: one language across both ends and shared protocol code, but Swift on server-side tooling and Linux CI is heavier, and PTY and MQTT libraries are less mature.
- **TypeScript on Bun**: reuses BeeSolve code directly, but PTY support and a stable long-running native daemon are weaker.
- **Rust**: excellent, but slower to iterate for a personal project.
