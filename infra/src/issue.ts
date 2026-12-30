import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import { DynamoDBDocumentClient, PutCommand } from "@aws-sdk/lib-dynamodb";
import { hashToken, newToken } from "./token";

/** Stores a new device token's SHA-256 and returns the token. It is shown once and never stored in plain text. */
export async function issueToken(props: {
  readonly table: string;
  readonly deviceId: string;
  readonly role: "agent" | "phone";
  readonly region: string;
  /** Without it the token never expires. */
  readonly lifetimeSeconds?: number;
}): Promise<string> {
  const token = newToken();
  const client = DynamoDBDocumentClient.from(new DynamoDBClient({ region: props.region }));
  await client.send(
    new PutCommand({
      TableName: props.table,
      Item: {
        tokenHash: hashToken(token),
        deviceId: props.deviceId,
        role: props.role,
        createdAt: Date.now(),
        ...(props.lifetimeSeconds == null ? {} : { expiresAt: Date.now() + props.lifetimeSeconds * 1000 }),
      },
      ConditionExpression: "attribute_not_exists(tokenHash)",
    }),
  );
  return token;
}
