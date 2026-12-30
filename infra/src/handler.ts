import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import { DynamoDBDocumentClient } from "@aws-sdk/lib-dynamodb";
import { createAuthorizer, type PairingLookup } from "./authorizer";
import { tokensTable } from "./credentials";

const tableName = process.env["TABLE_NAME"] ?? "";
const region = process.env["AWS_REGION"] ?? "";
const account = process.env["ACCOUNT_ID"] ?? "";
const documents = DynamoDBDocumentClient.from(new DynamoDBClient({}));

const lookup: PairingLookup = tokensTable({ client: documents, tableName }).lookup;

const authorize = createAuthorizer({ region, account, lookup });

interface IotAuthEvent {
  protocolData?: {
    mqtt?: { username?: string; password?: string; clientId?: string };
  };
}

const refreshSeconds = 300;
const maxConnectionSeconds = 3600;

export async function handler(event: IotAuthEvent) {
  const mqtt = event.protocolData?.mqtt;
  // The MQTT password arrives base64 encoded in the Lambda event.
  const password = mqtt?.password == null ? undefined : Buffer.from(mqtt.password, "base64").toString("utf8");
  const result = await authorize({
    clientId: mqtt?.clientId ?? "",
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
