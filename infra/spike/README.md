# M0.5 spike: IoT custom authorizer over MQTT 443

Region is always eu-central-1. Scripts:

- `./deploy.sh [--default]` creates role, Lambda (nodejs22.x), IoT authorizer (signingDisabled) and the invoke permission. Writes `.spike-env` (gitignored) with the token. `--default` also sets it as the account default authorizer. That changes auth for the whole account, so it refuses to run unless `CONFIRM_ACCOUNT_WIDE_DEFAULT=<account id>` is set.
- `./teardown.sh [--dry-run]` removes everything. Idempotent.
- `node probe.mjs [--mode=username|default]` independent check with the node `mqtt` package.

## Client connection parameters

- Host `a14g35njrk5yfg-ats.iot.eu-central-1.amazonaws.com`, port 443, TLS with ALPN `mqtt`.
- Username `<anything>?x-amz-customauthorizer-name=remote-spike-authorizer` (works without a default authorizer). With the default authorizer set, a plain username works.
- Password is the spike token (in `infra/spike/.spike-env`, key `SPIKE_TOKEN`).
- Client id must match `[A-Za-z0-9_-]{1,128}`. Topics: `remote/spike-device/*`.

## WebSocket

Select the authorizer with header `x-amz-customauthorizer-name: remote-spike-authorizer` or query `?x-amz-customauthorizer-name=...`. Token goes in header `x-remote-token` or query `token`.
