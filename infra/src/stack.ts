import { Stack, type StackProps } from "aws-cdk-lib";
import type { Construct } from "constructs";

/**
 * Skeleton only. Milestone M3 adds the IoT custom authorizer Lambda (src/authorizer.ts),
 * the IoT domain configuration with the authorizer attached, and the pairing table.
 * Clients connect directly to the IoT endpoint; there is no CloudFront distribution.
 * A distribution is only added if a browser client is built (see ADR-001).
 * See docs/adr-001-iot-core-transport.md and docs/adr-004-e2e-encryption-and-pairing.md.
 */
export class RemoteStack extends Stack {
  constructor(scope: Construct, id: string, props?: StackProps) {
    super(scope, id, props);
  }
}
