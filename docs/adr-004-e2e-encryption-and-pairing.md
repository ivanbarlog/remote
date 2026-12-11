# ADR-004: End-to-end encryption and QR pairing

## Status

Accepted

## Context

IoT Core sees every payload. A terminal stream contains code, tokens, and shell input, and input is equivalent to account access. Transport TLS only protects the hops. We need the relay to be untrusted.

## Decision

- Pair by QR code displayed by the agent. It contains device id, a one-time secret, and the agent static public key.
- Use the Noise protocol: `XX` for first pairing (both sides learn keys), then `IK` for later sessions (phone knows the agent key). Use ChaCha20-Poly1305, X25519, BLAKE2s.
- Encrypt each frame after the handshake, with the Noise nonce as replay protection.
- Handshake messages travel on the `ctl` topic.
- If a suitable Noise library is not available on iOS, fall back to libsodium primitives (`crypto_kx` plus secretstream) with the same pairing flow.
- The agent keeps an allow list of phone public keys. Phones keep the agent key in the Keychain.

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
