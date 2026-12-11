# Architecture

## Topic scheme

Topics follow `<scope>/<group>/<channel>`, ported from BeeSolve realtime-core.

- Ids match `[A-Za-z0-9_-]{1,128}`.
- A full topic is under 256 bytes and has at most 8 levels.
- A client holds at most 50 subscriptions.

Per-session channels:

| Topic | Direction | Content |
| --- | --- | --- |
| `remote/<deviceId>/<sessionId>/out` | agent to phone | PTY output |
| `remote/<deviceId>/<sessionId>/in` | phone to agent | keystrokes, paste |
| `remote/<deviceId>/<sessionId>/ctl` | both | hello, resize, signal, ack, close |

Here `scope` is `remote`, `group` is `<deviceId>`, and the channel is `<sessionId>/<name>`. `Topic` in `RemoteCore` builds and validates these.

## Message types

| Type | Meaning |
| --- | --- |
| `hello` | Handshake: protocol version, last received seq, capabilities |
| `data` | Terminal bytes (output or input) with a seq number |
| `resize` | Rows and columns of the phone viewport |
| `signal` | Send a signal (for example INT) to the foreground process |
| `ack` | Highest contiguous seq received |
| `close` | End the session |

## Payload encoding

AWS IoT Core accepts binary MQTT payloads, but the realtime-core envelope is JSON and the browser-style transports use text. Decision: frames are binary (a one byte type, varint seq, then body) after encryption, and the JSON form with base64 is kept only as a debug codec. Frame layout: `[type byte][uvarint seq][body]`, types 1 hello, 2 data, 3 resize, 4 signal, 5 ack, 6 close. The protocol version is in the `hello` body. `Message` in `RemoteCore` implements both codecs and `testdata/protocol.json` holds the vectors the Swift tests check. The file is the protocol spec, so another implementation can be verified against it. Base64 costs about 33 percent more bytes and is not used on the wire by default.

## Chunking

IoT Core limits a message to 128 KB. Larger payloads (large pastes, screen dumps on resume) use the chunk envelope from realtime-core: `{"$rt":1,"id","seq","total","len","data"}`. In this implementation `data` holds the base64 of a body slice and `len` is the body byte length, so binary frames can be chunked. Envelopes start with `{"$rt":`, which no binary frame does. `Chunk` splits and reassembles with bounds on concurrent ids, total size, and age so a peer cannot exhaust memory.

## Sequence numbers, ack, replay

- Each direction has its own monotonic `seq` on `data` frames.
- The receiver sends `ack` with the highest contiguous seq, periodically and on idle.
- The sender keeps a replay buffer (bounded, default 1 MiB) of unacked frames.
- On reconnect, `hello` carries the last received seq. The sender replays from there. If the buffer no longer covers it, the agent sends a screen snapshot from tmux instead (see ADR-006).
- Duplicates are dropped by seq.

## Reconnect state machine

States: `disconnected`, `connecting`, `connected`, `backoff`, `closed`.

- Backoff uses full jitter: `sleep = rand(0, min(30s, 1s * 2^n))`, floor 1 s, cap 30 s.
- Every attempt uses a fresh MQTT client id, because IoT Core drops the older connection when a client id is reused and that causes reconnect loops.
- Each attempt carries an `attemptId`. Callbacks from an older attempt are ignored, so a late disconnect event cannot tear down a newer connection.
- A successful `hello` exchange resets the backoff counter, and so does a connection that stays up for 60 s.
- The MQTT keepalive is at least 30 s.
- Each subscription is one channel. The client subscribes per channel, not with wildcards.

## Components

All shared code lives in the Swift package `RemoteCore` (`swift/`), used by the agent and the iOS app.

- `Transport` is a protocol (`connect`, `subscribe`, `publish`, events) with an MQTT implementation (M3) and `FakeBroker`, an in-memory implementation for tests and loopback mode.
- `SessionMachine` runs the state machine, and seq/ack and replay are added on top in M1 and M2.
- Crypto (M4) uses CryptoKit (Curve25519, ChaChaPoly, HKDF) and stores keys in the Keychain on Apple platforms.
- `AgentKit` (macOS agent only) runs `tmux` with `kiro-cli` on a PTY made by `forkpty` through the `CPty` shim, and exposes read, write, resize.
- `remote-agent` is the executable that wires them together.
