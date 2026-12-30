# Security audit

Target: `ivanbarlog/remote`, branch `main`, after PRs 21 and 22. The repository is public.

## Scope and limits

Read: `infra/` (CDK stack, authorizer, pairing service, `setup`, `issue-token`, spike), `swift/Sources/*` (RemoteCore, AgentKit, remote-agent), the Swift core of the iOS and Mac apps, `.github/workflows/ci.yml`, `Makefile`, `mise.toml`, manifests, `docs/`, and the synthesized `cdk.out` template.

Not done:
- The diffs of PRs 21 and 22 were not read. The current code of the new areas was reviewed instead: `setup`, `remote-agent stats`, `StatsLog`, `LinkStats`.
- Git history was not searched for secrets or private names.
- No AWS calls were made, so live AWS state is unverified.
- The build and the tests were not run.

## Summary

| Severity | Count |
| --- | --- |
| High | 0 |
| Medium | 4 |
| Low | 13 |
| Info | 4 |

No finding gives an unauthenticated remote attacker access to a session. The Noise encryption and the allow list hold that boundary.

## Medium

### M1: Revoking a phone from the CLI does not end its live session

Confirmed.

- Where: `remote-agent/Commands.swift` (`revoke`, about lines 70-90), `RemoteCore/AllowList.swift`, `RemoteCore/SecureChannel.swift` (`agentReceive`), `infra/src/pairing-app.ts` (`redeemBody`), `infra/src/credentials.ts` (`revokePhone`).
- The `onRevoke` hook that drops a session is set only in the running `serve()` process. The CLI edits the allow list file, and the running agent re-checks it only on a new handshake. An established session is never re-checked, and there is no rekeying or idle expiry.
- The server stores whatever `phoneKey` the phone sends and does not tie it to the Noise key. A modified client can redeem with a different value, so `/revoke` finds 0 tokens.
- Impact: a revoked phone keeps access for up to 300 s if its token is revoked, and up to 3600 s if the token is not revoked. This contradicts "cuts access at once" in `docs/security.md` and ADR-004.
- Fix: re-read the allow list on a timer and call `dropPeer`. Route `revoke` through the running process. Bind the Noise key to the stored `phoneKey`.

### M2: The pairing QR code is trusted without confirmation

Confirmed.

- Where: `ios/Remote/DeviceStore.swift` (`pair`, `add`), `RemoteCore/PairingCode.swift`.
- `host`, `auth` and `pairing` (any https URL) are only shape-checked. A code with the same device id and a different key silently replaces the existing paired Mac and its credentials.
- Impact: a malicious QR code points the phone at an attacker's broker.
- Fix: show a confirmation sheet with the host and the key fingerprint. Require explicit confirmation to replace an existing device.

### M3: Credentials never expire, and agent tokens cannot be revoked or rotated

Confirmed.

- Where: `infra/src/credentials.ts`, `infra/src/issue.ts`, `infra/scripts/setup.ts` (`--new-token`).
- Token items have no expiry. `--new-token` leaves the old agent token valid. `docs/security.md` promises short-lived tokens that are refreshed, and the code has no such refresh.
- Fix: add `expiresAt`, a `revokeAgent` operation, and revoke old agent tokens in `setup --new-token`.

### M4: No abuse or cost controls

Confirmed.

- Where: `infra/src/stack.ts`, `infra/src/policy.ts`.
- The public Function URL has no WAF, no reserved concurrency and no throttle on `/redeem`. The IoT authorizer has `signingDisabled: true`, so anyone can trigger a Lambda plus a DynamoDB read. There is no publish rate limit, and there are no alarms or budget.
- Fix: add a Budget and alarms, reserved concurrency, and a request body size cap.

## Low

- L1: A replayed Noise IK message 1 makes the agent replace the live session (`SecureChannel.swift`, `agentReceive`, about lines 188-200). Only someone who can read and publish the `in` topic can do it, such as AWS as the relay. The effect is denial of service.
- L2: Chunk reassembly (up to 32 MiB) and X25519 handshake work happen before authentication (`SessionLink.handle`, `Chunk.swift`). A holder of any phone token can use this.
- L3: The client-id prefix `<role>-<device>-` lets device `mac` use client id `agent-mac-2-x`, which belongs to device `mac-2`. It can disconnect that device (`policy.ts` `clientIdPrefix`, `authorizer.ts`).
- L4: OSC 52 writes to the iPhone clipboard with no prompt (`ios/Remote/TerminalSurface.swift`, `clipboardCopy`).
- L5: `docs/security.md` and ADR-004 describe things that are not built: Noise XX, key rotation, session expiry, token refresh and immediate revocation.
- L6: CI hardening gaps:
  - There is no `permissions:` block.
  - Actions are pinned by tag, not by commit SHA.
  - `live-iot` secrets are reachable through `workflow_dispatch` from any branch.
  - `-skipPackagePluginValidation` is set in CI and in the `Makefile`.
  - `@types/bun` is set to `latest`, and `mqtt` and `typescript` use caret ranges.
- L7: `setup.ts` runs `cdk deploy --require-approval never` (lines 25-33) and uses the default admin bootstrap. Re-running it after a `git pull` auto-approves IAM changes.
- L8: `infra/.remote-env` holds a live agent token and a phone token. The file is git-ignored and not in the index, but git history is unchecked. The tokens never expire (M3).
- L9: `AllowList.swift` has no cross-process file lock. `reload()` uses `try?` and fails open, so a corrupt file leaves a revoked phone listed. `authorize` swallows save errors.
- L10: Likely, not executed:
  - `REMOTE_TOKEN` is inherited by tmux and the PTY child when it is set in the environment of `run`.
  - `service()` builds the plist path from `CommandLine.arguments[0]`, which may be a bare name resolved against the current directory.
- L11: `docs/spikes/m0.5-swift-mqtt.md` (lines 60-140), `infra/spike/common.sh:5` and `infra/spike/README.md:11` say the spike authorizer, Lambda and OIDC role "stay deployed". They also publish the AWS account id, the endpoint host and the GitHub numeric ids. Whether the resources still exist needs verification.
- L12: IAM is broader than the code uses. The authorizer role has `Scan`. The pairing role has `Scan`, `DeleteItem` and `BatchWriteItem`.
- L13: The terminal-reply injection filter (`TerminalReplies.swift`) is applied only under tmux and works per frame. What SwiftTerm answers needs verification.

## Info

- I1: The authorizer still accepts the token from the `x-remote-token` header and the `token` query parameter. Nothing in the repo uses them.
- I2: The `stats` and `StatsLog` code has no security defect. It stores counters only, uses a `0700` directory and writes atomically. Edge cases: the prefix match mixes up device ids that contain `-`, a corrupt day file is silently reset, `stats` and `phones` call `loadOrCreate` on the Keychain key, and the price constant is hard-coded for `eu-central-1`.
- I3: The Mac app is unsandboxed, ad-hoc signed and has no hardened runtime.
- I4: `swift/Package.resolved` pins `rarestype/h`. Which package pulls it in was not confirmed.

## Checked and fine

- Noise: it matches the IK spec and a published vector. The prologue binds device and session. Sealed frames bind the handshake hash as associated data and use a replay window. Plaintext frames are dropped when encryption is on.
- Tokens and pairing: tokens are 256-bit and stored as SHA-256. `/redeem` returns one uniform error. Valibot validates all routes. The pairing service never sees the QR secret.
- Policy and input: the IoT policy is scoped per device and per role with no wildcard in ids. Ids, `--cwd`, `--port` and signals are validated.
- Key storage: Keychain items are this-device-only and not synced. The iOS key requires user presence. `devices.json` uses complete file protection.
- Stats: the agent never logs content.
- Dependencies: Swift packages use `exact` pins, and npm uses `bun.lock` with `--frozen-lockfile` in CI.

## Not verified

- Live AWS state and whether the spike resources exist.
- Git history for secrets and private names.
- GitHub repository settings.
- SwiftTerm query answers.
- CryptoKit handling of low-order Curve25519 points.
- The iOS UI files `SessionController`, `SessionView`, `PairView`, `QRScanner`, `MenuView`, plus Info.plist and entitlements.
- The build and the tests.
