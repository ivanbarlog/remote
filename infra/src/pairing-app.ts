import * as v from "valibot";
import type { PairingService } from "./pairing";

const base64url32 = v.pipe(v.string(), v.regex(/^[A-Za-z0-9_-]{43}$/));
const sha256Hex = v.pipe(v.string(), v.regex(/^[0-9a-f]{64}$/));

/** Every valid body is under 200 characters. */
const maxBodyCharacters = 2048;

const offerBody = v.object({ redeemKeyHash: sha256Hex });
const redeemBody = v.object({ redeemKey: base64url32, phoneKey: base64url32 });
const revokeBody = v.object({ phoneKey: base64url32 });

/**
 * HTTP surface of the pairing service, as a Fetch API handler:
 *
 * - `POST /offer`  `Authorization: Bearer <agent token>`, `{ redeemKeyHash }` -> 201 `{ deviceId, expiresAt }`
 * - `POST /redeem` `{ redeemKey, phoneKey }` -> 200 `{ deviceId, token }`
 * - `POST /revoke` `Authorization: Bearer <agent token>`, `{ phoneKey }` -> 200 `{ revoked }`
 *
 * Every failure of `/redeem` is the same 400, so a caller learns nothing about why.
 */
export function createPairingApp(service: PairingService): (request: Request) => Promise<Response> {
  return async (request) => {
    if (request.method !== "POST") return error(405, "method not allowed");
    const path = new URL(request.url).pathname;
    const text = await request.text();
    if (text.length > maxBodyCharacters) return error(413, "request too large");
    const body = parseJson(text);
    if (path === "/offer") return offer(service, request, body);
    if (path === "/redeem") return redeem(service, body);
    if (path === "/revoke") return revoke(service, request, body);
    return error(404, "not found");
  };
}

async function offer(service: PairingService, request: Request, body: unknown): Promise<Response> {
  const agentToken = bearer(request);
  if (agentToken == null) return error(401, "unauthorized");
  const parsed = v.safeParse(offerBody, body);
  if (!parsed.success) return error(400, "bad request");
  const result = await service.offer({ agentToken, redeemKeyHash: parsed.output.redeemKeyHash });
  if (result.kind === "unauthorized") return error(401, "unauthorized");
  if (result.kind === "throttled") return error(429, "too many requests");
  return Response.json({ deviceId: result.deviceId, expiresAt: result.expiresAt.toISOString() }, { status: 201 });
}

async function redeem(service: PairingService, body: unknown): Promise<Response> {
  const parsed = v.safeParse(redeemBody, body);
  if (!parsed.success) return error(400, "invalid pairing code");
  const result = await service.redeem(parsed.output);
  if (result.kind === "invalid") return error(400, "invalid pairing code");
  return Response.json({ deviceId: result.deviceId, token: result.token }, { headers: { "cache-control": "no-store" } });
}

async function revoke(service: PairingService, request: Request, body: unknown): Promise<Response> {
  const agentToken = bearer(request);
  if (agentToken == null) return error(401, "unauthorized");
  const parsed = v.safeParse(revokeBody, body);
  if (!parsed.success) return error(400, "bad request");
  const result = await service.revoke({ agentToken, phoneKey: parsed.output.phoneKey });
  if (result.kind === "unauthorized") return error(401, "unauthorized");
  return Response.json({ revoked: result.count });
}

function bearer(request: Request): string | null {
  const header = request.headers.get("authorization");
  if (header == null || !header.startsWith("Bearer ")) return null;
  const token = header.slice("Bearer ".length).trim();
  return token === "" ? null : token;
}

function parseJson(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function error(status: number, message: string): Response {
  return Response.json({ error: message }, { status });
}
