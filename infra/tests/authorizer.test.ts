import { describe, expect, test } from "bun:test";
import { createAuthorizer, stubPairingLookup } from "../src/authorizer";
import { buildPolicy } from "../src/policy";

const authorize = createAuthorizer({
  region: "eu-west-1",
  account: "123456789012",
  lookup: stubPairingLookup({ good: "mac1" }),
});

describe("authorizer", () => {
  test("allows a paired device and scopes the policy", async () => {
    const result = await authorize({ headers: { "x-remote-token": "good" }, query: {}, clientId: "agent-1" });
    expect(result.effect).toBe("allow");
    if (result.effect !== "allow") return;
    expect(result.deviceId).toBe("mac1");
    const resources = result.policy.Statement.flatMap((s) => s.Resource);
    expect(resources).toContain("arn:aws:iot:eu-west-1:123456789012:client/agent-1");
    expect(resources).toContain("arn:aws:iot:eu-west-1:123456789012:topic/remote/mac1/*");
    expect(resources).toContain("arn:aws:iot:eu-west-1:123456789012:topicfilter/remote/mac1/*");
  });

  test("accepts the token from the query string", async () => {
    const result = await authorize({ headers: {}, query: { token: "good" }, clientId: "c1" });
    expect(result.effect).toBe("allow");
  });

  test("accepts the token as the MQTT password", async () => {
    const result = await authorize({ headers: {}, query: {}, clientId: "c1", username: "mac1", password: "good" });
    expect(result.effect).toBe("allow");
  });

  test("denies a wrong MQTT password", async () => {
    const result = await authorize({ headers: {}, query: {}, clientId: "c1", password: "nope" });
    expect(result.effect).toBe("deny");
  });

  test.each([
    ["missing token", { headers: {}, query: {}, clientId: "c1" }],
    ["unknown token", { headers: { "x-remote-token": "nope" }, query: {}, clientId: "c1" }],
    ["bad client id", { headers: { "x-remote-token": "good" }, query: {}, clientId: "a/b" }],
  ])("denies: %s", async (_name, request) => {
    expect((await authorize(request)).effect).toBe("deny");
  });
});

describe("buildPolicy", () => {
  test("connect is limited to the client id ARN", () => {
    const policy = buildPolicy({ region: "r", account: "a", deviceId: "d", clientId: "c" });
    const connect = policy.Statement.find((s) => s.Action.includes("iot:Connect"));
    expect(connect?.Resource).toEqual(["arn:aws:iot:r:a:client/c"]);
    expect(policy.Statement.every((s) => !s.Resource.includes("*"))).toBe(true);
  });
});
