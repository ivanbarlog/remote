import { describe, expect, it } from "bun:test";
import { deviceIdFromHostName, parseSetupArguments } from "../src/setup-options";

const base = { environment: {}, hostName: "Ivan's MacBook Pro.local", defaultAgent: "/u/.local/bin/remote-agent" };

describe("parseSetupArguments", () => {
  it("defaults the device to the host name and the region to eu-central-1", () => {
    expect(parseSetupArguments({ ...base, args: [] })).toEqual({
      deviceId: "Ivan-s-MacBook-Pro",
      region: "eu-central-1",
      agent: "/u/.local/bin/remote-agent",
      newToken: false,
    });
  });

  it("takes flags over the environment", () => {
    const options = parseSetupArguments({
      ...base,
      environment: { AWS_REGION: "us-east-1" },
      args: ["--device", "work-mac", "--new-token", "--region", "eu-west-1"],
    });
    expect(options).toMatchObject({ deviceId: "work-mac", region: "eu-west-1", newToken: true });
    expect(parseSetupArguments({ ...base, environment: { AWS_REGION: "us-east-1" }, args: [] }).region).toBe("us-east-1");
  });

  it("rejects bad input", () => {
    expect(() => parseSetupArguments({ ...base, args: ["--device", "a/b"] })).toThrow("--device");
    expect(() => parseSetupArguments({ ...base, args: ["--region", "mars"] })).toThrow("region");
    expect(() => parseSetupArguments({ ...base, args: ["--force"] })).toThrow("unknown");
  });
});

describe("deviceIdFromHostName", () => {
  it("keeps only safe characters", () => {
    expect(deviceIdFromHostName("mac-1.local")).toBe("mac-1");
    expect(deviceIdFromHostName("???")).toBe("mac1");
  });
});
