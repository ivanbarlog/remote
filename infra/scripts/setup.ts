// One-command self-hosted install: deploys the stack into your own AWS account and logs this Mac's agent in.
//
//   bun run setup [--device ID] [--region REGION] [--agent PATH] [--new-token]
//
// Uses the AWS credentials of your shell (AWS_PROFILE or the default profile). Safe to run again: the stack
// deploy is a no-op when nothing changed, and a Mac that is already logged in keeps its token unless --new-token.
// The agent token goes straight from DynamoDB into remote-agent's Keychain item. It is never printed.
import { DescribeEndpointCommand, IoTClient } from "@aws-sdk/client-iot";
import { GetCallerIdentityCommand, STSClient } from "@aws-sdk/client-sts";
import { existsSync } from "node:fs";
import { homedir, hostname } from "node:os";
import { join } from "node:path";
import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import { DynamoDBDocumentClient } from "@aws-sdk/lib-dynamodb";
import { revokeAgentTokens } from "../src/credentials";
import { issueToken } from "../src/issue";
import { hashToken } from "../src/token";
import { parseSetupArguments } from "../src/setup-options";

const infraDirectory = join(import.meta.dir, "..");
const stateDirectory = process.env["REMOTE_STATE_DIR"] || join(homedir(), "Library/Application Support/remote");

const options = parseOrExit();
const account = await callerAccount(options.region);
step(`AWS account ${account}, region ${options.region}, device ${options.deviceId}`);

step("Bootstrapping CDK (once per account and region)");
await run(["bun", "x", "cdk", "bootstrap", `aws://${account}/${options.region}`]);

step("Deploying the remote stack");
const outputsFile = join(infraDirectory, "cdk.out", "setup-outputs.json");
await run(["bun", "x", "cdk", "deploy", "remote", "--require-approval", "broadening", "--outputs-file", outputsFile], {
  CDK_DEFAULT_ACCOUNT: account,
  REMOTE_REGION: options.region,
});
const outputs = await stackOutputs(outputsFile);
const endpoint = await iotEndpoint(options.region);

const configFile = join(stateDirectory, `${options.deviceId}-config.json`);
if (existsSync(configFile) && !options.newToken) {
  step(`This Mac is already logged in as ${options.deviceId}. Run with --new-token to issue a new agent token.`);
} else {
  step("Issuing the agent token and saving it in the Keychain");
  if (!existsSync(options.agent)) fail(`remote-agent not found at ${options.agent}. Run \`make mac-app\` first, or pass --agent.`);
  const token = await issueToken({ table: outputs.tokensTable, deviceId: options.deviceId, role: "agent", region: options.region });
  await run(
    [
      options.agent, "login", "--device-id", options.deviceId, "--endpoint", endpoint,
      "--authorizer", outputs.authorizerName, "--pairing-url", outputs.pairingUrl,
    ],
    { REMOTE_TOKEN: token },
  );
  const client = DynamoDBDocumentClient.from(new DynamoDBClient({ region: options.region }));
  const revoked = await revokeAgentTokens({
    client,
    tableName: outputs.tokensTable,
    deviceId: options.deviceId,
    keepTokenHash: hashToken(token),
  });
  if (revoked > 0) step(`Revoked ${revoked} earlier agent token(s) for ${options.deviceId}`);
}

console.log(`
Done. Next:
  - Open "Remote for Mac" (make mac-app installs it), add a folder and scan its code with the iPhone app.
  - Or from a terminal: ${options.agent} service install --device-id ${options.deviceId} --session main
                        ${options.agent} pair --device-id ${options.deviceId} --session main
Remove everything later with: cd infra && REMOTE_REGION=${options.region} bun x cdk destroy remote`);

function parseOrExit(): ReturnType<typeof parseSetupArguments> {
  try {
    return parseSetupArguments({
      args: process.argv.slice(2),
      environment: process.env,
      hostName: hostname(),
      defaultAgent: join(homedir(), ".local/bin/remote-agent"),
    });
  } catch (error) {
    fail(error instanceof Error ? error.message : String(error));
  }
}

async function callerAccount(region: string): Promise<string> {
  try {
    const identity = await new STSClient({ region }).send(new GetCallerIdentityCommand({}));
    if (identity.Account == null) fail("AWS did not return an account id");
    return identity.Account;
  } catch (error) {
    fail(`no usable AWS credentials (set AWS_PROFILE or run \`aws configure\`): ${String(error)}`);
  }
}

interface StackOutputs {
  readonly pairingUrl: string;
  readonly authorizerName: string;
  readonly tokensTable: string;
}

async function stackOutputs(file: string): Promise<StackOutputs> {
  const all: Record<string, Record<string, string> | undefined> = await Bun.file(file).json();
  const stack = all["remote"];
  const pairingUrl = stack?.["PairingUrl"];
  const authorizerName = stack?.["AuthorizerName"];
  const tokensTable = stack?.["TokensTable"];
  if (pairingUrl == null || authorizerName == null || tokensTable == null) fail(`stack outputs missing in ${file}`);
  return { pairingUrl, authorizerName, tokensTable };
}

async function iotEndpoint(region: string): Promise<string> {
  const response = await new IoTClient({ region }).send(new DescribeEndpointCommand({ endpointType: "iot:Data-ATS" }));
  if (response.endpointAddress == null) fail("IoT did not return a data endpoint");
  return response.endpointAddress;
}

async function run(command: readonly string[], extra: Record<string, string> = {}): Promise<void> {
  const child = Bun.spawn([...command], {
    cwd: infraDirectory,
    env: { ...process.env, AWS_REGION: options.region, ...extra },
    stdout: "inherit",
    stderr: "inherit",
    stdin: "inherit",
  });
  const status = await child.exited;
  if (status !== 0) fail(`${command.slice(0, 4).join(" ")} exited with ${status}`);
}

function step(message: string): void {
  console.log(`\n==> ${message}`);
}

function fail(message: string): never {
  console.error(`setup: ${message}`);
  process.exit(1);
}
