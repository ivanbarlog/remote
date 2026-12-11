# ADR-003: Raw PTY bytes now, structured protocol later

## Status

Accepted

## Context

`kiro-cli` can run as an interactive TUI, and it may also offer a structured interface such as ACP (Agent Client Protocol). A raw byte stream works with any program. A structured protocol gives a better mobile UX but depends on kiro-cli support.

## Decision

The first protocol carries raw PTY bytes in `data` frames, plus `resize`, `signal`, `hello`, `ack`, and `close` control frames (see docs/architecture.md). The frame header is a type byte followed by a varint seq. The protocol version is carried in the `hello` body, and new types can be added without a version bump. A future `acp` type can carry structured messages without breaking old peers, which ignore unknown types.

## Consequences

- Works today with `kiro-cli`, shells, vim, and anything else.
- The phone renders the terminal faithfully with SwiftTerm.
- No semantic understanding of the agent output, so no native mobile UI for approvals yet.
- Bandwidth is whatever the program emits, so the replay buffer and chunking must be bounded.

## Alternatives

- **ACP or custom structured protocol first**: richer UX, but blocks on kiro-cli support and loses generic terminal use.
- **SSH protocol over MQTT**: reuses a mature protocol, but brings its own key and channel model that overlaps with ours.
- **Text-only line mode**: breaks TUIs.
