# ADR-004: End-to-end encryption and QR pairing

## Status

Accepted

## Context

IoT Core sees every payload. A terminal stream contains code, tokens, and shell input, and input is equivalent to account access. Transport TLS only protects the hops. We need the relay to be untrusted.

## Decision

- Pair by QR code displayed by the agent. It contains device id, a one-time secret, and the agent static public key.
- The one-time pairing secret is stored with `@beesolve/action-tokens` (single use via `drainWhenValid`, TTL expiry, throttled creation). The phone exchanges it once for a long-lived device credential. That credential lives in the `Tokens` table as a SHA-256 hash, because it is checked on every connect and action-tokens decrements and stores values in plaintext.
- Use a Noise handshake: `XX` for first pairing (both sides learn keys), then `IK` for later sessions (phone knows the agent key). Use `Noise_*_25519_ChaChaPoly_SHA256`, because CryptoKit provides Curve25519, ChaChaPoly, SHA-256 and HKDF but not BLAKE2s.
- Encrypt each frame after the handshake, with the Noise nonce as replay protection.
- Handshake messages travel on the same per-direction topics as session frames (`in` from the phone, `out` from the agent), as a dedicated frame type. The `ctl` topic is not used (see docs/architecture.md).
- The handshake is implemented once in `RemoteCore` on top of CryptoKit, so the agent and the iOS app share it. There is no third-party crypto dependency. If a Noise pattern proves too costly to implement, fall back to X25519 key agreement, HKDF, and ChaChaPoly with per-direction counters, using the same pairing flow.
- The agent keeps an allow list of phone public keys. Both sides keep their private keys in the Keychain (agent: macOS Keychain, phone: iOS Keychain, device only).

## Consequences

- AWS sees only ciphertext, topic names, and sizes.
- Forward secrecy per session.
- Revocation is a local allow list edit, immediate.
- We own crypto integration risk, so use vetted libraries only and test with shared vectors.
- Lost pairing secrets require re-pairing in person at the Mac.

## Alternatives

- **TLS only**: AWS can read traffic.
- **Static shared key**: no forward secrecy, harder rotation.
- **Signal-style double ratchet**: more than needed for a two-party interactive stream.
- **Cognito identities only**: authenticates users but does not hide payloads from the relay.
