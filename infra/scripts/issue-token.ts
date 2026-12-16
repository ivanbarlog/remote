// Usage: bun run issue-token --table <name> --device <deviceId> --role agent|phone
// Prints the token once. Only its SHA-256 hash is stored.
import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import { DynamoDBDocumentClient, PutCommand } from "@aws-sdk/lib-dynamodb";
import { hashToken, newToken } from "../src/token";

const options = parseArguments(process.argv.slice(2));
const token = newToken();
const client = DynamoDBDocumentClient.from(new DynamoDBClient({ region: "eu-central-1" }));
await client.send(
  new PutCommand({
    TableName: options.table,
    Item: { tokenHash: hashToken(token), deviceId: options.device, role: options.role, createdAt: Date.now() },
    ConditionExpression: "attribute_not_exists(tokenHash)",
  }),
);
console.log(token);

function parseArguments(args: string[]): { table: string; device: string; role: "agent" | "phone" } {
  const values: Record<string, string> = {};
  for (let index = 0; index < args.length; index += 2) {
    const name = args[index];
    const value = args[index + 1];
    if (name == null || !name.startsWith("--") || value == null) fail(`bad arguments near ${name ?? ""}`);
    values[name.slice(2)] = value;
  }
  const { table, device, role } = values;
  if (table == null || device == null || (role !== "agent" && role !== "phone")) fail("need --table, --device and --role agent|phone");
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(device)) fail("--device must match [A-Za-z0-9_-]{1,128}");
  return { table, device, role };
}

function fail(message: string): never {
  console.error(message);
  process.exit(1);
}
