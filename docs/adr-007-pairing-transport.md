# ADR-007: Pairing transport, Function URL now, IoT possible later

## Status

Accepted. Implemented: Lambda Function URL. Documented, not built: IoT.

## Context

A phone that has just scanned the QR code has no IoT credential yet, so it cannot use the authenticated IoT connection
to ask for one. It needs one unauthenticated call: "here is my one-time redeem key, give me a phone token". The agent
needs one authenticated call to register that key first. Two places can serve these calls.

## Decision

Serve pairing from a public Lambda Function URL now. Keep the pairing logic independent of the transport, so it can
move onto IoT Core without touching the logic or the stored data.

### Protocol (both transports)

1. The agent creates a 32 byte QR secret. The phone uses it inside the Noise handshake (ADR-004).
2. Both sides derive `redeemKey = base64url(HMAC-SHA256(secret, "remote-redeem-v1"))`. The service sees only this
   key, and only its SHA-256 at offer time. It cannot recover the secret, so it cannot complete the Noise pairing.
3. `offer`: the agent, authenticated with its token, stores `sha256(redeemKey)` as a one-time `@beesolve/action-tokens`
   entry: owner = device id (one live offer per device), 5 minute expiry, 10 s creation throttle per device.
4. `redeem`: the phone sends `redeemKey` and its Noise public key. The service drains the offer and writes a new phone
   token, with the phone key, into the `Tokens` table. Every failure returns the same error.

### Code layout

| Layer | Infra (TypeScript) | Client (Swift) |
| --- | --- | --- |
| Logic, no I/O | `src/pairing.ts` `createPairingService` | `PairingKeys`, `PairingCode` |
| Storage | `src/offers.ts` (action-tokens), `src/credentials.ts` (Tokens table) | - |
| Transport, today | `src/pairing-app.ts` (Fetch API), `src/pairing-handler.ts` (Function URL) | `HTTPPairingClient` |
| Transport, IoT | `src/pairing-iot-handler.ts` (to write) | `MqttPairingClient` (to write) |

The QR code carries the service location as `pairing=<https URL>`. An IoT variant would use a different value
(for example `pairing=mqtt`), so old and new phones can tell which client to use.

### Function URL (implemented)

- `POST /offer` with `Authorization: Bearer <agent token>` and `{ redeemKeyHash }`.
- `POST /redeem` with `{ redeemKey, phoneKey }`, answered with `{ deviceId, token }` and `cache-control: no-store`.
- Auth type NONE. Protection: offers need an agent token, redeems need a 256 bit one-time key, inputs are validated
  with Valibot, and a failed redeem costs one DynamoDB read.

Risk: the URL is public, so anyone can make the Lambda run. There is no reserved concurrency because the sandbox
account's concurrency limit is low. If abuse shows up, add AWS WAF (Function URLs cannot attach WAF directly, so this
means CloudFront in front, which ADR-001 avoided) or move to IoT.

### IoT (documented, not built)

The authorizer gets a second, credential-free mode:

- Username `pair?x-amz-customauthorizer-name=remote-authorizer`, empty password, client id `pair-<random>`.
- Policy: `iot:Connect` on that client id only, `iot:Publish` on `remote-pair/<clientId>/redeem`, `iot:Subscribe` and
  `iot:Receive` on `remote-pair/<clientId>/result`. `disconnectAfterSeconds` 60.
- An IoT rule `SELECT *, clientid() AS clientId FROM 'remote-pair/+/redeem'` invokes `pairing-iot-handler.ts`. It calls
  the same `createPairingService().redeem`, then publishes the result with `iot-data:Publish` to
  `remote-pair/<clientId>/result`. The handler's role may publish only under `remote-pair/*/result`.
- `offer` can stay on the agent's normal authenticated connection: the agent publishes to `remote/<deviceId>/pairing/offer`,
  and a second rule invokes `createPairingService().offer` with the device id taken from the topic (the authorizer
  already restricts the agent to its own device).

What it gains: no public HTTP endpoint, one network path for the app.
What it costs: an unauthenticated authorizer mode (every anonymous connect invokes the authorizer Lambda), two IoT rules,
an iot-data client, and request/response correlation over pub/sub. Rate limiting is weaker than WAF.

### Migration from Function URL to IoT

1. Add the authorizer mode, rules and `pairing-iot-handler.ts`. Both transports share `createPairingService`, the
   action-tokens table and the `Tokens` table, so no data moves.
2. Add `MqttPairingClient` in Swift and choose it when the code has `pairing=mqtt`.
3. Agents emit `pairing=mqtt`. Offers already pending on the Function URL still redeem there.
4. After the longest offer lifetime (5 minutes) plus the time old app versions stay in use, remove the Function URL.

Migrating back is the same steps in reverse.

## Consequences

- Phones pair with nothing but the QR code.
- `POST /revoke` (agent token, `{ phoneKey }`) marks every token issued to that phone on the agent's device revoked.
  It finds them with a query on the `byDevicePhone` index (`deviceId`, `phoneKey`). `remote-agent revoke --pairing-url`
  calls it after removing the phone from the allow list. The agent refuses the phone at once. IoT refuses new
  connections at once and closes an open one at its next policy refresh, within 300 s.
