/** Options for `bun run setup`, the one-command self-hosted install. */
export interface SetupOptions {
  readonly deviceId: string;
  readonly region: string;
  readonly agent: string;
  /** Issue a new agent token even when this Mac is already logged in. */
  readonly newToken: boolean;
}

const safeId = /^[A-Za-z0-9_-]{1,128}$/;

/** Parses `--device`, `--region`, `--agent` and `--new-token`. Throws with a message for the user. */
export function parseSetupArguments(props: {
  readonly args: readonly string[];
  readonly environment: Record<string, string | undefined>;
  readonly hostName: string;
  readonly defaultAgent: string;
}): SetupOptions {
  const values: Record<string, string> = {};
  let newToken = false;
  for (let index = 0; index < props.args.length; index += 1) {
    const name = props.args[index];
    if (name === "--new-token") {
      newToken = true;
      continue;
    }
    const value = props.args[index + 1];
    if (name == null || !["--device", "--region", "--agent"].includes(name) || value == null) {
      throw new Error(`unknown or incomplete argument ${name ?? ""}`);
    }
    values[name.slice(2)] = value;
    index += 1;
  }
  const deviceId = values["device"] ?? deviceIdFromHostName(props.hostName);
  if (!safeId.test(deviceId)) throw new Error("--device must match [A-Za-z0-9_-]{1,128}");
  const region = values["region"] ?? props.environment["AWS_REGION"] ?? props.environment["AWS_DEFAULT_REGION"] ?? "eu-central-1";
  if (!/^[a-z]{2}(-[a-z]+)+-\d$/.test(region)) throw new Error(`not an AWS region: ${region}`);
  return { deviceId, region, agent: values["agent"] ?? props.defaultAgent, newToken };
}

/** "Ivan's MacBook Pro.local" becomes "Ivan-s-MacBook-Pro". */
export function deviceIdFromHostName(hostName: string): string {
  const cleaned = hostName
    .replace(/\.local$/, "")
    .replace(/[^A-Za-z0-9_-]/g, "-")
    .replace(/-+/g, "-")
    .replace(/^-|-$/g, "")
    .slice(0, 60);
  return cleaned.length > 0 ? cleaned : "mac1";
}
