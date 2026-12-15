# ADR-001: AWS IoT Core MQTT as the transport

## Status

Accepted

## Context

The Mac sits behind NAT and the phone roams between networks. We need a relay both sides can reach with outbound connections only. The author already runs BeeSolve realtime packages on IoT Core, which gives a tested topic scheme, chunking, and reconnect logic to port.

## Decision

Use AWS IoT Core MQTT. Clients connect directly to the IoT endpoint. There is no CloudFront distribution. BeeSolve puts CloudFront in front only because a browser can send its HttpOnly cookie solely to the app's origin. Native Swift clients have no such limit. Port the topic scheme `<scope>/<group>/<channel>`, chunk envelope, and reconnect state machine from BeeSolve. Per-session topics live under `remote/<deviceId>/<sessionId>/`.

Authentication options considered:

- **(a) Custom authorizer, direct (default).** MQTT over TLS on port 443 with ALPN `mqtt`, or WebSocket with custom headers. The client sends a token as the MQTT username and password (or a header or query parameter). The authorizer Lambda verifies it and returns a policy scoped to one device. Unlike the BeeSolve contract, the authorizer request must expose the MQTT username and password. The scaffold authorizer (`infra/src/authorizer.ts`) accepts them.
- **(b) Per-device X.509 certificate.** Mutual TLS, no Lambda. Needs certificate provisioning and rotation per device.
- **(c) Cognito or SigV4 WebSocket.** Needs AWS credentials on the device.

Option (a) is the default because it is closest to the existing design and needs no per-device certificate lifecycle. Milestone M0.5 verified live on Linux only (the Apple code paths compile in macOS CI, but no live connection from Apple code has been made yet; that needs the `live-iot` CI run) that mqtt-nio 2.13.0 reaches IoT Core with this authorizer on port 443, both with ALPN `mqtt` (token as MQTT password) and over WebSocket with custom headers, so option (b) looks unnecessary for the agent, to be confirmed on macOS. Details in [the spike report](spikes/m0.5-swift-mqtt.md). The username must carry `?x-amz-customauthorizer-name=<name>` unless a default authorizer is set, and a refused token surfaces as a closed connection, not a CONNACK code.

CloudFront may be added later, only if a browser client is built.

## Consequences

- No inbound port, VPN, or self-hosted server.
- Pay per message and connection minute, small at personal scale.
- 128 KB message limit, so chunking is required.
- Topic limits (256 bytes, 8 levels, 50 subscriptions) shape the design.
- AWS sees metadata, so payloads must be encrypted end to end (ADR-004).
- Latency is a broker round trip, acceptable for a terminal.
- Without CloudFront there is one hop less, no 60 s idle timeout from the CDN, and less CDK.
- The authorizer must handle credentials sent as MQTT username and password.

## Alternatives

- **Tailscale and SSH**: simple, but needs a VPN app and gives no custom client.
- **Self-hosted WebSocket relay**: full control, but we run and secure a server.
- **WebRTC data channel**: lower latency, but needs signaling and TURN, which is more moving parts.
- **AppSync or API Gateway WebSockets**: workable, but weaker fit for per-device scoped pub/sub than IoT policies.
