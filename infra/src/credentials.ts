import { ConditionalCheckFailedException } from "@aws-sdk/client-dynamodb";
import type { DynamoDBDocumentClient } from "@aws-sdk/lib-dynamodb";
import { GetCommand, PutCommand, UpdateCommand } from "@aws-sdk/lib-dynamodb";
import { queryAll } from "@beesolve/dynamo-helpers";
import type { CredentialStore, TokenOwner } from "./pairing";
import { hashToken, newToken } from "./token";

/** Index on the `Tokens` table: partition `deviceId`, sort `phoneKey`. Only redeemed phone tokens carry `phoneKey`. */
export const phoneIndexName = "byDevicePhone";

/** Index on the `Tokens` table: partition `deviceId`, sort `role`. Used to revoke every agent token of a device. */
export const roleIndexName = "byDeviceRole";

/**
 * Revokes the agent tokens of a device, except `keepTokenHash`. Run after issuing a replacement so a rotated
 * agent token stops working. Returns how many tokens were revoked.
 */
export async function revokeAgentTokens(props: {
  readonly client: DynamoDBDocumentClient;
  readonly tableName: string;
  readonly deviceId: string;
  readonly keepTokenHash?: string;
}): Promise<number> {
  const items = await queryAll({
    dynamo: props.client,
    input: {
      TableName: props.tableName,
      IndexName: roleIndexName,
      KeyConditionExpression: "deviceId = :device AND #role = :role",
      ExpressionAttributeNames: { "#role": "role" },
      ExpressionAttributeValues: { ":device": props.deviceId, ":role": "agent" },
      ProjectionExpression: "tokenHash",
    },
  });
  const hashes = items.flatMap((item) =>
    typeof item["tokenHash"] === "string" && item["tokenHash"] !== props.keepTokenHash ? [item["tokenHash"]] : [],
  );
  const revokedAt = Date.now();
  const results = await Promise.all(
    hashes.map((tokenHash) => markRevoked({ client: props.client, tableName: props.tableName, tokenHash, revokedAt })),
  );
  return results.filter(Boolean).length;
}

/** The `Tokens` table: one item per credential, keyed by the SHA-256 of the token. */
export function tokensTable(props: { readonly client: DynamoDBDocumentClient; readonly tableName: string }): CredentialStore {
  return {
    lookup: async (token) => {
      const result = await props.client.send(
        new GetCommand({ TableName: props.tableName, Key: { tokenHash: hashToken(token) } }),
      );
      return toOwner(result.Item);
    },
    issuePhone: async ({ deviceId, phoneKey }) => {
      const token = newToken();
      await props.client.send(
        new PutCommand({
          TableName: props.tableName,
          Item: { tokenHash: hashToken(token), deviceId, role: "phone", phoneKey, createdAt: Date.now() },
          ConditionExpression: "attribute_not_exists(tokenHash)",
        }),
      );
      return token;
    },
    revokePhone: async ({ deviceId, phoneKey }) => {
      const items = await queryAll({
        dynamo: props.client,
        input: {
          TableName: props.tableName,
          IndexName: phoneIndexName,
          KeyConditionExpression: "deviceId = :device AND phoneKey = :phone",
          ExpressionAttributeValues: { ":device": deviceId, ":phone": phoneKey },
          ProjectionExpression: "tokenHash",
        },
      });
      const hashes = items.flatMap((item) => (typeof item["tokenHash"] === "string" ? [item["tokenHash"]] : []));
      // The index projects keys only, so already revoked tokens are skipped by the update condition, not a filter.
      const revokedAt = Date.now();
      const results = await Promise.all(
        hashes.map((tokenHash) => markRevoked({ client: props.client, tableName: props.tableName, tokenHash, revokedAt })),
      );
      return results.filter(Boolean).length;
    },
  };
}

interface MarkRevokedProps {
  readonly client: DynamoDBDocumentClient;
  readonly tableName: string;
  readonly tokenHash: string;
  readonly revokedAt: number;
}

/** Returns false when the token was already revoked or no longer exists. */
async function markRevoked(props: MarkRevokedProps): Promise<boolean> {
  try {
    await props.client.send(
      new UpdateCommand({
        TableName: props.tableName,
        Key: { tokenHash: props.tokenHash },
        UpdateExpression: "SET revokedAt = :at",
        ConditionExpression: "attribute_exists(tokenHash) AND attribute_not_exists(revokedAt)",
        ExpressionAttributeValues: { ":at": props.revokedAt },
      }),
    );
    return true;
  } catch (error) {
    if (error instanceof ConditionalCheckFailedException) return false;
    throw error;
  }
}

function toOwner(item: Record<string, unknown> | undefined): TokenOwner | null {
  if (item == null) return null;
  const { deviceId, role } = item;
  if (typeof deviceId !== "string" || (role !== "agent" && role !== "phone")) return null;
  if (typeof item["revokedAt"] === "number") return null;
  if (typeof item["expiresAt"] === "number" && item["expiresAt"] <= Date.now()) return null;
  return { deviceId, role };
}
