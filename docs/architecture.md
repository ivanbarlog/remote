# Architecture

## Topic scheme

Topics follow `<scope>/<group>/<channel>`, ported from BeeSolve realtime-core.

- Ids match `[A-Za-z0-9_-]{1,128}`.
- A full topic is under 256 bytes and has at most 8 levels.
- A client holds at most 50 subscriptions.

Per-session channels:

| Topic | Direction | Content |
| --- | --- | --- |
| `remote/<deviceId>/<sessionId>/out` | agent to phone | every frame the agent sends: `data`, `hello`, `ack`, `close` |
| `remote/<deviceId>/<sessionId>/in` | phone to agent | every frame the phone sends: `data`, `hello`, `ack`, `resize`, `signal` |

Each side publishes only on its own topic and subscribes only to the other one, so no client receives its own messages. The `ctl` channel from the first design is not used.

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
| `handshake` | Noise IK message. An empty body from the agent asks the phone to handshake again |
| `sealed` | `[8 byte nonce][ChaChaPoly ciphertext and tag]` over another frame (ADR-004) |

## Payload encoding

AWS IoT Core accepts binary MQTT payloads, but the realtime-core envelope is JSON and the browser-style transports use text. Decision: frames are binary (a one byte type, varint seq, then body) after encryption, and the JSON form with base64 is kept only as a debug codec. Frame layout: `[type byte][uvarint seq][body]`, types 1 hello, 2 data, 3 resize, 4 signal, 5 ack, 6 close, 7 handshake, 8 sealed. With encryption on, only `handshake`, `sealed` and a refusal `close` appear on the wire. The protocol version is in the `hello` body. `Message` in `RemoteCore` implements both codecs and `testdata/protocol.json` holds the vectors the Swift tests check. The file is the protocol spec, so another implementation can be verified against it. Base64 costs about 33 percent more bytes and is not used on the wire by default.

## Chunking

IoT Core limits a message to 128 KB. Larger payloads (large pastes, screen dumps on resume) use the chunk envelope from realtime-core: `{"$rt":1,"id","seq","total","len","data"}`. In this implementation `data` holds the base64 of a body slice and `len` is the body byte length, so binary frames can be chunked. Envelopes start with `{"$rt":`, which no binary frame does. `Chunk` splits and reassembles with bounds on concurrent ids, total size, and age so a peer cannot exhaust memory.

## Sequence numbers, ack, replay

Implemented by `ReliableChannel` (no I/O) and `SessionLink` (transport, topics, chunking) in `RemoteCore`.

- Only `data` frames are sequenced. Each direction has its own counter starting at 1. `resize`, `signal` and `close` carry seq 0 and are not replayed. The phone re-sends its size after each `hello`.
- The receiver sends `ack` (seq = highest contiguous seq received) after every 16 accepted frames and when idle (1 s timer).
- The sender keeps a replay buffer (bounded, default 1 MiB) of unacked `data` frames. The oldest frames are evicted first.
- After every connect both sides send `hello`. `lastSeq` is the highest contiguous seq the sender has received. `seq` is the lowest seq the sender can still replay (its next seq when the buffer is empty, 0 means unspecified).
- On `hello` the receiver trims its buffer through `lastSeq`, answers with its own `hello`, and replays every buffered frame after `lastSeq`. A `hello` carrying the reserved capability `hello-reply` is an answer and is not answered, so peers cannot loop. Both sides send a first `hello` because either may subscribe last and miss the other's.
- If the peer's `hello.seq` is above our `lastSeq + 1`, the peer evicted frames we missed. We skip ahead to `hello.seq - 1` and report lost output, and the agent should send a screen snapshot from tmux (ADR-006, M6).
- A frame with a gap (seq above `lastSeq + 1`) is dropped and triggers one `hello` with `hello-reply` as a resync request, until an in-order frame arrives.
- Duplicates (seq at or below `lastSeq`) are dropped.
- Each side has a random epoch, sent in `hello` as `epoch=<hex>`, plus `peer=<hex>` for the peer epoch it has seen.
  When the peer's epoch changes (it restarted), the receive counter starts over and unacked outgoing frames are
  renumbered from 1, so input typed during an agent restart still arrives. A hello's numbers, and acks, apply only once
  the peer names our current epoch, because a hello built before the peer saw us describes the previous process.
- A freshly started agent sends an empty `handshake` frame, so a phone still connected to the old agent handshakes
  again at once. A phone ignores that request while its own handshake is in flight, so the two cannot cross.
- Frames above 100 KiB are chunked (see Chunking) after encoding, and reassembled before decoding.

Known limits:

- MQTT QoS 0 does not report loss. A lost final frame is noticed only when the next frame or a `hello` arrives.
- `close` is not replayed, so a phone that is offline when the command exits sees the exit only if it reconnects while the agent is still up and the agent resends it. This is not implemented yet.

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

- `Transport` is a protocol (`connect`, `subscribe`, `publish`, events) with `MqttTransport` (mqtt-nio, TLS on 443 with ALPN `mqtt`, custom authorizer in the MQTT username and password, one fresh `MQTTClient` per connect) and `FakeBroker`, an in-memory implementation for tests and loopback mode.
- `SessionMachine` runs the reconnect state machine. `ReliableChannel` adds seq, ack and replay. `SessionLink` combines them with a `Transport`, topics and chunking.
- Crypto (M4) uses CryptoKit (Curve25519, ChaChaPoly, HKDF) and stores keys in the Keychain on Apple platforms.
- `AgentKit` (macOS agent only) runs `tmux` with `kiro-cli` on a PTY made by `forkpty` through the `CPty` shim, and exposes read, write, resize.
- `remote-agent` is the executable that wires them together. `remote-agent --device-id ID --session ID --endpoint HOST --authorizer NAME [-- command]` runs a command on a PTY through IoT Core, with the token in `REMOTE_TOKEN`.
- `remote-client` is the CLI test client with the same options. It attaches the local terminal (raw mode, Ctrl-] quits) to an agent session and sends the window size when the agent says hello.
