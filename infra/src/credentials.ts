import type { DynamoDBDocumentClient } from "@aws-sdk/lib-dynamodb";
import { GetCommand, PutCommand, UpdateCommand } from "@aws-sdk/lib-dynamodb";
import { queryAll } from "@beesolve/dynamo-helpers";
import type { CredentialStore, TokenOwner } from "./pairing";
import { hashToken, newToken } from "./token";

/** Index on the `Tokens` table: partition `deviceId`, sort `phoneKey`. Only redeemed phone tokens carry `phoneKey`. */
export const phoneIndexName = "byDevicePhone";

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
          FilterExpression: "attribute_not_exists(revokedAt)",
          ExpressionAttributeValues: { ":device": deviceId, ":phone": phoneKey },
          ProjectionExpression: "tokenHash",
        },
      });
      const hashes = items.flatMap((item) => (typeof item["tokenHash"] === "string" ? [item["tokenHash"]] : []));
      const revokedAt = Date.now();
      await Promise.all(
        hashes.map((tokenHash) =>
          props.client.send(
            new UpdateCommand({
              TableName: props.tableName,
              Key: { tokenHash },
              UpdateExpression: "SET revokedAt = :at",
              ConditionExpression: "attribute_exists(tokenHash)",
              ExpressionAttributeValues: { ":at": revokedAt },
            }),
          ),
        ),
      );
      return hashes.length;
    },
  };
}

function toOwner(item: Record<string, unknown> | undefined): TokenOwner | null {
  if (item == null) return null;
  const { deviceId, role } = item;
  if (typeof deviceId !== "string" || (role !== "agent" && role !== "phone")) return null;
  if (typeof item["revokedAt"] === "number") return null;
  return { deviceId, role };
}
