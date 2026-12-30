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
2. **Scoped policy.** `iot:Connect` only on the caller's own client id prefix. `iot:Subscribe` and `iot:Receive` only on `remote/<deviceId>/*`. `iot:Publish` only on `remote/<deviceId>/*`, with the phone allowed on `in` and the agent on `out`.
3. **QR pairing.** The agent shows a QR code with device id, one-time pairing secret, and its static public key. The phone scans it, runs the handshake, and stores the agent key in the Keychain.
4. **End-to-end encryption.** Noise `IK` for every session, including the first (the QR code carries the agent key) provides mutual authentication and forward secrecy. The handshake is built on CryptoKit primitives in the shared `RemoteCore` package. See ADR-004.
5. **Key rotation.** Session keys are new for every handshake. There is no rekeying inside a session and no byte or time threshold yet. Static keys can be re-paired at any time.
6. **Credential lifetime.** IoT tokens do not expire by default and there is no refresh. An IoT connection is cut after 3600 s and re-authorized every 300 s, so a revoked token stops working within those limits. Tokens can carry an optional `expiresAt`. `bun run setup --new-token` revokes the earlier agent tokens of the device. Sessions have no idle timeout or maximum age.
7. **Revocation.** The agent holds the allow list of phone public keys. A running agent reads the list every 5 seconds and closes the session of a phone that is no longer listed. `remote-agent revoke` removes the key from the list and does not need the agent to be told. A phone token that is not revoked on the server still connects to the broker, but cannot open a session. An unreadable allow list refuses every phone.
8. **Replay protection.** The Noise transport nonce and per-direction seq reject replays.

## Residual risk

- Metadata (device id, timing, message sizes) is visible to AWS.
- A compromised Mac or phone defeats the model.
- Terminal output may contain secrets, so the agent must never log payloads.
