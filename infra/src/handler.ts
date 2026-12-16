import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import { DynamoDBDocumentClient, GetCommand } from "@aws-sdk/lib-dynamodb";
import { createAuthorizer, type PairingLookup } from "./authorizer";
import { hashToken } from "./token";

const tableName = process.env["TABLE_NAME"] ?? "";
const region = process.env["AWS_REGION"] ?? "";
const account = process.env["ACCOUNT_ID"] ?? "";
const documents = DynamoDBDocumentClient.from(new DynamoDBClient({}));

const lookup: PairingLookup = async (token) => {
  const result = await documents.send(new GetCommand({ TableName: tableName, Key: { tokenHash: hashToken(token) } }));
  const item = result.Item;
  if (item == null) return null;
  const { deviceId, role } = item;
  if (typeof deviceId !== "string" || (role !== "agent" && role !== "phone")) return null;
  if (typeof item["revokedAt"] === "number") return null;
  return { deviceId, role };
};

const authorize = createAuthorizer({ region, account, lookup });

interface IotAuthEvent {
  protocolData?: {
    mqtt?: { username?: string; password?: string; clientId?: string };
    http?: { headers?: Record<string, string>; queryString?: string };
  };
}

const refreshSeconds = 300;
const maxConnectionSeconds = 3600;

export async function handler(event: IotAuthEvent) {
  const mqtt = event.protocolData?.mqtt;
  const http = event.protocolData?.http;
  const headers: Record<string, string> = {};
  for (const [name, value] of Object.entries(http?.headers ?? {})) headers[name.toLowerCase()] = value;
  const query = Object.fromEntries(new URLSearchParams(http?.queryString ?? ""));
  // The MQTT password arrives base64 encoded in the Lambda event.
  const password = mqtt?.password == null ? undefined : Buffer.from(mqtt.password, "base64").toString("utf8");
  const result = await authorize({
    headers,
    query,
    clientId: mqtt?.clientId ?? query["clientId"] ?? "ws-client",
    username: mqtt?.username,
    password,
  });
  if (result.effect === "deny") {
    return { isAuthenticated: false, principalId: "denied", policyDocuments: [], refreshAfterSeconds: refreshSeconds, disconnectAfterSeconds: refreshSeconds };
  }
  return {
    isAuthenticated: true,
    principalId: result.deviceId.replace(/[^A-Za-z0-9]/g, "").slice(0, 128) || "device",
    policyDocuments: [JSON.stringify(result.policy)],
    refreshAfterSeconds: refreshSeconds,
    disconnectAfterSeconds: maxConnectionSeconds,
  };
}
