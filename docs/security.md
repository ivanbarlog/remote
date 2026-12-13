# Security

## Assets and threats

Asset: a shell-equivalent session on the user's Mac. Anyone who can inject input owns the Mac user account.

Threats:

- A stranger connects to IoT Core and publishes to a session's `in` topic.
- A stranger subscribes to `out` and reads terminal content.
- AWS or a network observer reads payloads.
- A stolen or lost phone keeps access.
- Replay of old captured frames.

## Gaps in the BeeSolve realtime model

The BeeSolve realtime packages are built for public, low-sensitivity broadcast. Reusing them as is would be unsafe here.

| BeeSolve behavior | Why it is a problem for a terminal |
| --- | --- |
| Clients cannot publish | The phone must publish keystrokes |
| `iot:Connect` allowed on `*` | Any client id may connect, no per-device identity |
| Payloads are plaintext at IoT | AWS and anyone with broker access can read the session |
| Policy revocation floor of about 300 s | A revoked device keeps access for minutes |
| Auth relies on a browser cookie via CloudFront and ignores MQTT username and password | Native clients connect directly to IoT Core, so the authorizer reads the MQTT username and password (ADR-001) |

## Mitigations

1. **Device-pairing authorizer.** A custom authorizer validates a signed device token and returns a policy for exactly one device pair.
2. **Scoped policy.** `iot:Connect` only on the caller's own client id prefix. `iot:Subscribe` and `iot:Receive` only on `remote/<deviceId>/*`. `iot:Publish` only on `remote/<deviceId>/*`, with the phone allowed on `in` and `ctl` and the agent on `out` and `ctl`.
3. **QR pairing.** The agent shows a QR code with device id, one-time pairing secret, and its static public key. The phone scans it, runs the handshake, and stores the agent key in the Keychain.
4. **End-to-end encryption.** Noise (XX for first pairing, IK afterwards) provides mutual authentication and forward secrecy. The handshake is built on CryptoKit primitives in the shared `RemoteCore` package. See ADR-004.
5. **Key rotation.** Session keys rotate on every new session and at a byte or time threshold. Static keys can be re-paired at any time.
6. **Session expiry.** Sessions expire after idle time and a maximum age. Tokens are short lived (minutes) and refreshed over the authenticated channel.
7. **Revocation.** The agent holds the allow list of phone public keys. Removing a key cuts access at once, independent of IoT policy caching.
8. **Replay protection.** The Noise transport nonce and per-direction seq reject replays.

## Residual risk

- Metadata (device id, timing, message sizes) is visible to AWS.
- A compromised Mac or phone defeats the model.
- Terminal output may contain secrets, so the agent must never log payloads.
