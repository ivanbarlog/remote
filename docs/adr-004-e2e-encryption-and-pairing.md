# ADR-004: End-to-end encryption and QR pairing

## Status

Accepted

## Context

IoT Core sees every payload. A terminal stream contains code, tokens, and shell input, and input is equivalent to account access. Transport TLS only protects the hops. We need the relay to be untrusted.

## Decision

- Pair by QR code displayed by the agent. It contains device id, a one-time secret, and the agent static public key.
- The one-time pairing secret is stored with `@beesolve/action-tokens` (single use via `drainWhenValid`, TTL expiry, throttled creation). The phone exchanges it once for a long-lived device credential. That credential lives in the `Tokens` table as a SHA-256 hash, because it is checked on every connect and action-tokens decrements and stores values in plaintext.
- Use `Noise_IK_25519_ChaChaPoly_SHA256` for every session, including the first. The QR code already gives the phone the agent's static key, so `XX` is not needed. CryptoKit provides Curve25519, ChaChaPoly, SHA-256 and HMAC but not BLAKE2s. `NoiseHandshake` in `RemoteCore` matches the published cacophony IK vector (`testdata/noise-ik-vector.json`).
- The prologue is `remote-v1|<deviceId>|<sessionId>`, so a handshake cannot be moved to another device or session.
- The phone's first message carries the one-time pairing secret as its payload. It is encrypted to the agent's static key, so the relay never sees it. After pairing the payload is empty and the agent recognizes the phone by its static key.
- Each frame after the handshake is a `sealed` frame: an 8 byte explicit nonce, then ChaChaPoly over the inner frame with the handshake hash as associated data. MQTT QoS 0 can lose and reorder frames, so the receiver uses a 64 frame replay window instead of Noise's implicit counter. The seq/ack/replay layer runs inside the encryption.
- Every reconnect runs a fresh handshake, which gives a new key per connection. The agent answers a sealed frame it cannot open with an empty `handshake` frame (at most once per second), and the phone handshakes again.
- An unauthorized phone gets a plaintext `close` with reason `unauthorized`. It is informational only, because anyone can forge it.
- Handshake messages travel on the same per-direction topics as session frames (`in` from the phone, `out` from the agent), as a dedicated frame type. The `ctl` topic is not used (see docs/architecture.md).
- The handshake is implemented once in `RemoteCore` on top of CryptoKit, so the agent and the iOS app share it. There is no third-party crypto dependency. If a Noise pattern proves too costly to implement, fall back to X25519 key agreement, HKDF, and ChaChaPoly with per-direction counters, using the same pairing flow.
- The agent keeps an allow list of phone public keys (`AllowList`, a 0600 JSON file). Removing a phone refuses its next handshake. The running agent rereads the list every 5 seconds and ends the session of a phone that is no longer listed (`SessionLink.dropPeer`).
- Both sides keep their private keys in the Keychain as this-device-only, non-synchronizable items (`KeychainKeyStore`). On iOS the item requires user presence (Face ID, Touch ID or passcode). The CLI test client uses a 0600 file.

### Not yet implemented

- `remote-agent revoke --pairing-url` also revokes the phone's IoT tokens (see ADR-007).
- Rekeying within a long connection. Each reconnect rekeys, and IoT disconnects after at most 1 hour, which bounds the key lifetime.

## Consequences

- AWS sees only ciphertext, topic names, and sizes.
- Forward secrecy per session.
- Revocation is a local allow list edit. It applies within about 5 seconds.
- We own crypto integration risk, so use vetted libraries only and test with shared vectors.
- Lost pairing secrets require re-pairing in person at the Mac.

## Alternatives

- **TLS only**: AWS can read traffic.
- **Static shared key**: no forward secrecy, harder rotation.
- **Signal-style double ratchet**: more than needed for a two-party interactive stream.
- **Cognito identities only**: authenticates users but does not hide payloads from the relay.
