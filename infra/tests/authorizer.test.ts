import { describe, expect, test } from "bun:test";
import { createAuthorizer, stubPairingLookup } from "../src/authorizer";
import { buildPolicy } from "../src/policy";
import { hashToken, newToken } from "../src/token";

const authorize = createAuthorizer({
  region: "eu-west-1",
  account: "123456789012",
  lookup: stubPairingLookup({
    agentToken: { deviceId: "mac1", role: "agent" },
    phoneToken: { deviceId: "mac1", role: "phone" },
  }),
});

describe("authorizer", () => {
  test("allows an agent and scopes the policy to its own channels", async () => {
    const result = await authorize({ headers: { "x-remote-token": "agentToken" }, query: {}, clientId: "agent-mac1-1-ab" });
    expect(result.effect).toBe("allow");
    if (result.effect !== "allow") return;
    expect(result.deviceId).toBe("mac1");
    const publish = result.policy.Statement.find((s) => s.Action.includes("iot:Publish"));
    const subscribe = result.policy.Statement.find((s) => s.Action.includes("iot:Subscribe"));
    expect(publish?.Resource).toEqual(["arn:aws:iot:eu-west-1:123456789012:topic/remote/mac1/*/out"]);
    expect(subscribe?.Resource).toEqual(["arn:aws:iot:eu-west-1:123456789012:topicfilter/remote/mac1/*/in"]);
  });

  test("a phone publishes on in and receives on out", async () => {
    const result = await authorize({ headers: {}, query: {}, clientId: "phone-mac1-1-ab", password: "phoneToken" });
    expect(result.effect).toBe("allow");
    if (result.effect !== "allow") return;
    const publish = result.policy.Statement.find((s) => s.Action.includes("iot:Publish"));
    const receive = result.policy.Statement.find((s) => s.Action.includes("iot:Receive"));
    expect(publish?.Resource).toEqual(["arn:aws:iot:eu-west-1:123456789012:topic/remote/mac1/*/in"]);
    expect(receive?.Resource).toEqual(["arn:aws:iot:eu-west-1:123456789012:topic/remote/mac1/*/out"]);
  });

  test("accepts the token from the query string", async () => {
    const result = await authorize({ headers: {}, query: { token: "agentToken" }, clientId: "agent-mac1-1" });
    expect(result.effect).toBe("allow");
  });

  test("a phone token cannot connect with the agent client id", async () => {
    const result = await authorize({ headers: {}, query: {}, clientId: "agent-mac1-1-ab", password: "phoneToken" });
    expect(result.effect).toBe("deny");
  });

  test("a token cannot connect with another device's client id", async () => {
    const result = await authorize({ headers: {}, query: {}, clientId: "agent-mac2-1-ab", password: "agentToken" });
    expect(result.effect).toBe("deny");
  });

  test("denies a wrong MQTT password", async () => {
    const result = await authorize({ headers: {}, query: {}, clientId: "agent-mac1-1", password: "nope" });
    expect(result.effect).toBe("deny");
  });

  test.each([
    ["missing token", { headers: {}, query: {}, clientId: "agent-mac1-1" }],
    ["unknown token", { headers: { "x-remote-token": "nope" }, query: {}, clientId: "agent-mac1-1" }],
    ["bad client id", { headers: { "x-remote-token": "agentToken" }, query: {}, clientId: "a/b" }],
  ])("denies: %s", async (_name, request) => {
    expect((await authorize(request)).effect).toBe("deny");
  });
});

describe("buildPolicy", () => {
  test("connect is limited to the client id ARN and nothing uses a bare wildcard", () => {
    const policy = buildPolicy({ region: "r", account: "a", deviceId: "d", role: "agent", clientId: "c" });
    const connect = policy.Statement.find((s) => s.Action.includes("iot:Connect"));
    expect(connect?.Resource).toEqual(["arn:aws:iot:r:a:client/c"]);
    expect(policy.Statement.every((s) => s.Resource.every((resource) => resource !== "*"))).toBe(true);
  });

  test("neither role can read the topic it publishes on", () => {
    for (const role of ["agent", "phone"] as const) {
      const policy = buildPolicy({ region: "r", account: "a", deviceId: "d", role, clientId: "c" });
      const publish = policy.Statement.find((s) => s.Action.includes("iot:Publish"))?.Resource[0];
      const receive = policy.Statement.find((s) => s.Action.includes("iot:Receive"))?.Resource[0];
      expect(publish).not.toBe(receive);
    }
  });
});

describe("token", () => {
  test("hash is stable SHA-256 hex and tokens are unique", () => {
    expect(hashToken("abc")).toBe("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    expect(newToken()).not.toBe(newToken());
    expect(newToken().length).toBeGreaterThanOrEqual(43);
  });
});
