# ADR-005: SwiftTerm for the iOS terminal renderer

## Status

Accepted

## Context

The phone app needs a terminal emulator view that handles escape sequences, colors, alternate screen, mouse, and touch keyboard input. Options are SwiftTerm and libghostty.

## Decision

Use SwiftTerm. It is a Swift package with a ready iOS `TerminalView`, a pure Swift emulator core, and a delegate for sending input. Defer libghostty until it offers a stable embeddable API for iOS.

The app depends on SwiftTerm only through a small `TerminalSurface` adapter so the renderer can be swapped.

## Consequences

- Fast path to a working app with Swift Package Manager.
- The emulator core builds on Linux, so some tests can run in CI here.
- SwiftTerm has fewer GPU-level optimizations than Ghostty, which is fine at phone scale.
- A later swap costs only the adapter.

## Alternatives

- **libghostty**: excellent fidelity and performance, but the embedding API and iOS story are not stable yet.
- **xterm.js in a WKWebView**: mature, but adds a web layer, worse touch keyboard integration, and bridging overhead.
- **Custom renderer**: large effort with no benefit.
