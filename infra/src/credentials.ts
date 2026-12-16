import type { DynamoDBDocumentClient } from "@aws-sdk/lib-dynamodb";
import { GetCommand, PutCommand } from "@aws-sdk/lib-dynamodb";
import type { CredentialStore, TokenOwner } from "./pairing";
import { hashToken, newToken } from "./token";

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
  };
}

function toOwner(item: Record<string, unknown> | undefined): TokenOwner | null {
  if (item == null) return null;
  const { deviceId, role } = item;
  if (typeof deviceId !== "string" || (role !== "agent" && role !== "phone")) return null;
  if (typeof item["revokedAt"] === "number") return null;
  return { deviceId, role };
}
