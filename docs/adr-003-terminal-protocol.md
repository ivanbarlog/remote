# ADR-003: Raw PTY bytes in a custom binary frame

## Status

Accepted

## Context

`kiro-cli` can run as an interactive TUI, and it may also offer a structured interface such as ACP (Agent Client Protocol). A raw byte stream works with any program. A structured protocol gives a better mobile UX but depends on kiro-cli support.

## Decision

The first protocol carries raw PTY bytes in `data` frames, plus `resize`, `signal`, `hello`, `ack`, and `close` control frames (see docs/architecture.md). The frame header is a type byte followed by a varint seq. The protocol version is carried in the `hello` body, and new types can be added without a version bump. A future `acp` type can carry structured messages without breaking old peers, which ignore unknown types.

### Wire format

Each MQTT payload is `[type byte][uvarint seq][body]`. Payloads are end-to-end encrypted (ADR-004), so IoT sees opaque ciphertext. The outer format only needs to be small and exact. The JSON plus base64 codec exists for debugging only.

### Messages and byte-stream semantics

- Phone to Mac: input bytes (Ctrl-C is byte `0x03`), `resize` (cols, rows), optional `signal`, `ack`.
- Mac to phone: raw PTY output bytes, `exit` status, `hello`, `ping`.
- Both directions: sequence numbers. The Mac keeps a replay buffer so a session can resume after reconnect.

PTY output is a byte stream, not text. ANSI escapes are included, and a UTF-8 character or escape sequence can be split across messages. The protocol preserves order and never interprets the bytes. The phone feeds them straight to SwiftTerm.

### Evolution rules

- Keep the protocol version in `hello`.
- Receivers ignore unknown type bytes.
- Variable-length fields are length-prefixed.

### Why not gRPC or protobuf

gRPC needs HTTP/2, and MQTT is the transport. swift-protobuf would add a schema, code generation, and a dependency for a small message set. MessagePack and CBOR were also considered. Revisit protobuf only if the message set grows a lot or non-Swift clients appear.

### Chunking note

Chunk data is currently base64 encoded although MQTT payloads are binary. This only affects messages above 100 KiB. A binary chunk header would remove the 33% overhead. This is a possible later optimisation, not planned work.

## Consequences

- Works today with `kiro-cli`, shells, vim, and anything else.
- The phone renders the terminal faithfully with SwiftTerm.
- No semantic understanding of the agent output, so no native mobile UI for approvals yet.
- Bandwidth is whatever the program emits, so the replay buffer and chunking must be bounded.

## Alternatives

- **ACP or custom structured protocol first**: richer UX, but blocks on kiro-cli support and loses generic terminal use.
- **SSH protocol over MQTT**: reuses a mature protocol, but brings its own key and channel model that overlaps with ours.
- **Text-only line mode**: breaks TUIs.
