// Usage: bun run issue-token --table <name> --device <deviceId> --role agent|phone
// Prints the token once. Only its SHA-256 hash is stored. The region comes from AWS_REGION (default eu-central-1).
import { issueToken } from "../src/issue";

const options = parseArguments(process.argv.slice(2));
console.log(
  await issueToken({
    table: options.table,
    deviceId: options.device,
    role: options.role,
    region: process.env["AWS_REGION"] ?? "eu-central-1",
  }),
);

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
