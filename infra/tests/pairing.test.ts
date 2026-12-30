import { describe, expect, test } from "bun:test";
import {
  createPairingService,
  OfferThrottled,
  type CredentialStore,
  type OfferStore,
  type TokenOwner,
} from "../src/pairing";
import { createPairingApp } from "../src/pairing-app";
import { hashToken } from "../src/token";

interface Offer {
  readonly deviceId: string;
  readonly expiresAt: Date;
  used: boolean;
}

function memoryOffers(clock: { now: Date }): OfferStore & { readonly offers: Record<string, Offer> } {
  const offers: Record<string, Offer> = {};
  const lastCreated: Record<string, Date> = {};
  return {
    offers,
    create: async ({ deviceId, redeemKeyHash, expiresAt, throttleSeconds }) => {
      const last = lastCreated[deviceId];
      if (last != null && clock.now.getTime() - last.getTime() < throttleSeconds * 1000) throw new OfferThrottled();
      lastCreated[deviceId] = clock.now;
      for (const [hash, offer] of Object.entries(offers)) if (offer.deviceId === deviceId) delete offers[hash];
      offers[redeemKeyHash] = { deviceId, expiresAt, used: false };
    },
    take: async (redeemKeyHash) => {
      const offer = offers[redeemKeyHash];
      if (offer == null || offer.used || offer.expiresAt <= clock.now) return null;
      offer.used = true;
      return offer.deviceId;
    },
  };
}

function memoryCredentials(): CredentialStore & { readonly issued: Array<{ deviceId: string; phoneKey: string }> } {
  const owners: Record<string, TokenOwner> = {
    agentToken: { deviceId: "mac1", role: "agent" },
    otherAgentToken: { deviceId: "mac2", role: "agent" },
    phoneToken: { deviceId: "mac1", role: "phone" },
  };
  const issued: Array<{ deviceId: string; phoneKey: string }> = [];
  const phoneKeys: Record<string, string> = {};
  return {
    issued,
    lookup: async (token) => owners[token] ?? null,
    issuePhone: async ({ deviceId, phoneKey }) => {
      issued.push({ deviceId, phoneKey });
      const token = `issued-${issued.length}`;
      owners[token] = { deviceId, role: "phone" };
      phoneKeys[token] = phoneKey;
      return token;
    },
    revokePhone: async ({ deviceId, phoneKey }) => {
      const matches = Object.keys(phoneKeys).filter((token) => phoneKeys[token] === phoneKey && owners[token]?.deviceId === deviceId);
      for (const token of matches) {
        delete owners[token];
        delete phoneKeys[token];
      }
      return matches.length;
    },
  };
}

function setup() {
  const clock = { now: new Date("2026-01-01T00:00:00Z") };
  const offers = memoryOffers(clock);
  const credentials = memoryCredentials();
  const service = createPairingService({ offers, credentials, hash: hashToken, now: () => clock.now });
  return { clock, offers, credentials, service, app: createPairingApp(service) };
}

const redeemKey = "r".repeat(43);
const phoneKey = "p".repeat(43);

function post(path: string, body: unknown, token?: string): Request {
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (token != null) headers["authorization"] = `Bearer ${token}`;
  return new Request(`https://pairing.example${path}`, { method: "POST", headers, body: JSON.stringify(body) });
}

describe("pairing service", () => {
  test("agent offers, phone redeems once and gets a phone token for that device", async () => {
    const { service, credentials } = setup();
    const offer = await service.offer({ agentToken: "agentToken", redeemKeyHash: hashToken(redeemKey) });
    expect(offer.kind).toBe("created");
    const first = await service.redeem({ redeemKey, phoneKey });
    expect(first).toEqual({ kind: "redeemed", deviceId: "mac1", token: "issued-1" });
    expect(credentials.issued).toEqual([{ deviceId: "mac1", phoneKey }]);
    expect(await service.redeem({ redeemKey, phoneKey })).toEqual({ kind: "invalid" });
  });

  test("only an agent token can create offers", async () => {
    const { service } = setup();
    expect((await service.offer({ agentToken: "phoneToken", redeemKeyHash: hashToken(redeemKey) })).kind).toBe("unauthorized");
    expect((await service.offer({ agentToken: "nope", redeemKeyHash: hashToken(redeemKey) })).kind).toBe("unauthorized");
  });

  test("offers expire", async () => {
    const { service, clock } = setup();
    await service.offer({ agentToken: "agentToken", redeemKeyHash: hashToken(redeemKey) });
    clock.now = new Date(clock.now.getTime() + 301_000);
    expect(await service.redeem({ redeemKey, phoneKey })).toEqual({ kind: "invalid" });
  });

  test("offer creation is throttled per device and a new offer replaces the old one", async () => {
    const { service, clock } = setup();
    await service.offer({ agentToken: "agentToken", redeemKeyHash: hashToken(redeemKey) });
    expect((await service.offer({ agentToken: "agentToken", redeemKeyHash: hashToken("x".repeat(43)) })).kind).toBe("throttled");
    clock.now = new Date(clock.now.getTime() + 11_000);
    expect((await service.offer({ agentToken: "agentToken", redeemKeyHash: hashToken("x".repeat(43)) })).kind).toBe("created");
    expect(await service.redeem({ redeemKey, phoneKey })).toEqual({ kind: "invalid" });
  });
});

describe("revoke", () => {
  test("an agent revokes its phone's IoT token, and only on its own device", async () => {
    const { service, credentials } = setup();
    await service.offer({ agentToken: "agentToken", redeemKeyHash: hashToken(redeemKey) });
    const redeemed = await service.redeem({ redeemKey, phoneKey });
    if (redeemed.kind !== "redeemed") throw new Error("redeem failed");
    expect(await service.revoke({ agentToken: "otherAgentToken", phoneKey })).toEqual({ kind: "revoked", count: 0 });
    expect(await credentials.lookup(redeemed.token)).not.toBeNull();
    expect(await service.revoke({ agentToken: "agentToken", phoneKey })).toEqual({ kind: "revoked", count: 1 });
    expect(await credentials.lookup(redeemed.token)).toBeNull();
    expect(await service.revoke({ agentToken: "phoneToken", phoneKey })).toEqual({ kind: "unauthorized" });
  });

  test("over HTTP", async () => {
    const { app, service } = setup();
    await service.offer({ agentToken: "agentToken", redeemKeyHash: hashToken(redeemKey) });
    await service.redeem({ redeemKey, phoneKey });
    expect((await app(post("/revoke", { phoneKey }))).status).toBe(401);
    expect((await app(post("/revoke", { phoneKey: "x" }, "agentToken"))).status).toBe(400);
    const response = await app(post("/revoke", { phoneKey }, "agentToken"));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ revoked: 1 });
  });
});

describe("pairing HTTP app", () => {
  test("offer then redeem over HTTP", async () => {
    const { app } = setup();
    const offer = await app(post("/offer", { redeemKeyHash: hashToken(redeemKey) }, "agentToken"));
    expect(offer.status).toBe(201);
    expect(await offer.json()).toMatchObject({ deviceId: "mac1" });
    const redeemed = await app(post("/redeem", { redeemKey, phoneKey }));
    expect(redeemed.status).toBe(200);
    expect(redeemed.headers.get("cache-control")).toBe("no-store");
    expect(await redeemed.json()).toEqual({ deviceId: "mac1", token: "issued-1" });
  });

  test("redeem failures all look the same", async () => {
    const { app } = setup();
    const unknown = await app(post("/redeem", { redeemKey, phoneKey }));
    const malformed = await app(post("/redeem", { redeemKey: "short", phoneKey }));
    expect(unknown.status).toBe(400);
    expect(malformed.status).toBe(400);
    expect(await unknown.json()).toEqual(await malformed.json());
  });

  test.each([
    ["no token", post("/offer", { redeemKeyHash: hashToken(redeemKey) }), 401],
    ["phone token", post("/offer", { redeemKeyHash: hashToken(redeemKey) }, "phoneToken"), 401],
    ["bad hash", post("/offer", { redeemKeyHash: "abc" }, "agentToken"), 400],
    ["unknown path", post("/nope", {}), 404],
    ["GET", new Request("https://pairing.example/redeem"), 405],
    ["oversized body", post("/redeem", { redeemKey, phoneKey, padding: "x".repeat(4000) }), 413],
    ["not JSON", new Request("https://pairing.example/redeem", { method: "POST", body: "{" }), 400],
  ])("rejects: %s", async (_name, request, status) => {
    const { app } = setup();
    expect((await app(request)).status).toBe(status);
  });
});
