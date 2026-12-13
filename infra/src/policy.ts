/**
 * Pure IoT policy builder. Placeholder for milestone M3, kept free of aws-cdk and
 * aws-lambda imports so it can be tested without installing them.
 *
 * - Connect is allowed only on the caller's own client id ARN.
 * - Publish, Subscribe and Receive are scoped to `remote/<deviceId>/*`.
 */
export interface PolicyDocument {
  readonly Version: "2012-10-17";
  readonly Statement: ReadonlyArray<{
    readonly Effect: "Allow";
    readonly Action: ReadonlyArray<string>;
    readonly Resource: ReadonlyArray<string>;
  }>;
}

export interface BuildPolicyProps {
  readonly region: string;
  readonly account: string;
  readonly deviceId: string;
  readonly clientId: string;
}

export const scope = "remote";

export function buildPolicy(props: BuildPolicyProps): PolicyDocument {
  const prefix = `arn:aws:iot:${props.region}:${props.account}:`;
  const topics = `${scope}/${props.deviceId}/*`;
  return {
    Version: "2012-10-17",
    Statement: [
      { Effect: "Allow", Action: ["iot:Connect"], Resource: [`${prefix}client/${props.clientId}`] },
      { Effect: "Allow", Action: ["iot:Publish"], Resource: [`${prefix}topic/${topics}`] },
      { Effect: "Allow", Action: ["iot:Receive"], Resource: [`${prefix}topic/${topics}`] },
      { Effect: "Allow", Action: ["iot:Subscribe"], Resource: [`${prefix}topicfilter/${topics}`] },
    ],
  };
}
