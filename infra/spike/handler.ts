import { createAuthorizer, stubPairingLookup } from "../src/authorizer";

/** Spike Lambda: wraps createAuthorizer. SPIKE_TOKEN env var maps to SPIKE_DEVICE_ID. */
const region = process.env["SPIKE_REGION"] ?? "eu-central-1";
const account = process.env["SPIKE_ACCOUNT"] ?? "";
const deviceId = process.env["SPIKE_DEVICE_ID"] ?? "spike-device";
const token = process.env["SPIKE_TOKEN"] ?? "";

const authorize = createAuthorizer({
  region,
  account,
  lookup: stubPairingLookup(token === "" ? {} : { [token]: { deviceId, role: "agent" } }),
});

interface IotAuthEvent {
  protocolData?: {
    mqtt?: { username?: string; password?: string; clientId?: string };
    http?: { headers?: Record<string, string>; queryString?: string };
  };
}

export async function handler(event: IotAuthEvent) {
  const mqtt = event.protocolData?.mqtt;
  const http = event.protocolData?.http;
  const headers: Record<string, string> = {};
  for (const [k, v] of Object.entries(http?.headers ?? {})) headers[k.toLowerCase()] = v;
  const query = Object.fromEntries(new URLSearchParams(http?.queryString ?? ""));
  // Password arrives base64 encoded in the Lambda event.
  const password = mqtt?.password === undefined ? undefined : Buffer.from(mqtt.password, "base64").toString("utf8");
  const result = await authorize({
    headers,
    query,
    clientId: mqtt?.clientId ?? query["clientId"] ?? "ws-client",
    username: mqtt?.username,
    password,
  });
  if (result.effect === "deny") {
    return { isAuthenticated: false, principalId: "denied", policyDocuments: [], refreshAfterSeconds: 300, disconnectAfterSeconds: 300 };
  }
  return {
    isAuthenticated: true,
    principalId: result.deviceId.replace(/[^A-Za-z0-9]/g, "").slice(0, 128) || "device",
    policyDocuments: [JSON.stringify(result.policy)],
    refreshAfterSeconds: 300,
    disconnectAfterSeconds: 3600,
  };
}
