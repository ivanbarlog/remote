/**
 * Pure IoT policy builder, free of aws-cdk and aws-lambda imports so it can be tested alone.
 *
 * - Connect is allowed only on the caller's own client id ARN.
 * - The agent publishes on `remote/<deviceId>/<sessionId>/out` and subscribes to `.../in`.
 * - The phone does the opposite. No role can read its own topic.
 */
export interface PolicyDocument {
  readonly Version: "2012-10-17";
  readonly Statement: ReadonlyArray<{
    readonly Effect: "Allow";
    readonly Action: ReadonlyArray<string>;
    readonly Resource: ReadonlyArray<string>;
  }>;
}

export type Role = "agent" | "phone";

export interface BuildPolicyProps {
  readonly region: string;
  readonly account: string;
  readonly deviceId: string;
  readonly role: Role;
  readonly clientId: string;
}

export const scope = "remote";

/**
 * Client ids must be `<role>-<deviceId>-<attempt>[-<suffix>]` with a numeric attempt. Device ids may contain `-`,
 * so a bare prefix match would let device `mac` use an id that belongs to device `mac-2`. IoT drops an existing
 * connection when a client id is reused.
 */
export function isClientIdOf(props: { readonly role: Role; readonly deviceId: string; readonly clientId: string }): boolean {
  const prefix = `${props.role}-${props.deviceId}-`;
  if (!props.clientId.startsWith(prefix)) return false;
  return /^[0-9]+(-[A-Za-z0-9_]+)?$/.test(props.clientId.slice(prefix.length));
}

export function buildPolicy(props: BuildPolicyProps): PolicyDocument {
  const prefix = `arn:aws:iot:${props.region}:${props.account}:`;
  const [publishChannel, receiveChannel] = props.role === "agent" ? ["out", "in"] : ["in", "out"];
  const publishTopic = `${scope}/${props.deviceId}/*/${publishChannel}`;
  const receiveTopic = `${scope}/${props.deviceId}/*/${receiveChannel}`;
  return {
    Version: "2012-10-17",
    Statement: [
      { Effect: "Allow", Action: ["iot:Connect"], Resource: [`${prefix}client/${props.clientId}`] },
      { Effect: "Allow", Action: ["iot:Publish"], Resource: [`${prefix}topic/${publishTopic}`] },
      { Effect: "Allow", Action: ["iot:Receive"], Resource: [`${prefix}topic/${receiveTopic}`] },
      { Effect: "Allow", Action: ["iot:Subscribe"], Resource: [`${prefix}topicfilter/${receiveTopic}`] },
    ],
  };
}
