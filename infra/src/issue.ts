import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import { DynamoDBDocumentClient, PutCommand } from "@aws-sdk/lib-dynamodb";
import { hashToken, newToken } from "./token";

/** Stores a new device token's SHA-256 and returns the token. It is shown once and never stored in plain text. */
export async function issueToken(props: {
  readonly table: string;
  readonly deviceId: string;
  readonly role: "agent" | "phone";
  readonly region: string;
}): Promise<string> {
  const token = newToken();
  const client = DynamoDBDocumentClient.from(new DynamoDBClient({ region: props.region }));
  await client.send(
    new PutCommand({
      TableName: props.table,
      Item: { tokenHash: hashToken(token), deviceId: props.deviceId, role: props.role, createdAt: Date.now() },
      ConditionExpression: "attribute_not_exists(tokenHash)",
    }),
  );
  return token;
}
