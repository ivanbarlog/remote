# ADR-001: AWS IoT Core MQTT as the transport

## Status

Accepted

## Context

The Mac sits behind NAT and the phone roams between networks. We need a relay both sides can reach with outbound connections only. The author already runs BeeSolve realtime packages on IoT Core, which gives a tested topic scheme, chunking, and reconnect logic to port.

## Decision

Use AWS IoT Core MQTT (over TLS on port 8883 for the agent, WebSocket with a custom authorizer for the phone). Port the topic scheme `<scope>/<group>/<channel>`, chunk envelope, and reconnect state machine from BeeSolve. Per-session topics live under `remote/<deviceId>/<sessionId>/`.

## Consequences

- No inbound port, VPN, or self-hosted server.
- Pay per message and connection minute, small at personal scale.
- 128 KB message limit, so chunking is required.
- Topic limits (256 bytes, 8 levels, 50 subscriptions) shape the design.
- AWS sees metadata, so payloads must be encrypted end to end (ADR-004).
- Latency is a broker round trip, acceptable for a terminal.

## Alternatives

- **Tailscale and SSH**: simple, but needs a VPN app and gives no custom client.
- **Self-hosted WebSocket relay**: full control, but we run and secure a server.
- **WebRTC data channel**: lower latency, but needs signaling and TURN, which is more moving parts.
- **AppSync or API Gateway WebSockets**: workable, but weaker fit for per-device scoped pub/sub than IoT policies.
