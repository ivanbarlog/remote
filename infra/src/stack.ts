import { CfnOutput, Duration, RemovalPolicy, Stack, type StackProps } from "aws-cdk-lib";
import { AttributeType, BillingMode, Table } from "aws-cdk-lib/aws-dynamodb";
import { CfnAuthorizer } from "aws-cdk-lib/aws-iot";
import { Architecture, Runtime } from "aws-cdk-lib/aws-lambda";
import { NodejsFunction } from "aws-cdk-lib/aws-lambda-nodejs";
import { ServicePrincipal } from "aws-cdk-lib/aws-iam";
import { LogGroup, RetentionDays } from "aws-cdk-lib/aws-logs";
import type { Construct } from "constructs";

export const authorizerName = "remote-authorizer";

/**
 * Clients connect directly to the IoT data endpoint and select this authorizer by name in the MQTT
 * username. There is no CloudFront distribution and no account-wide default authorizer.
 * Tokens live in the `tokens` table as SHA-256 hashes (see scripts/issue-token.ts).
 */
export class RemoteStack extends Stack {
  readonly tokens: Table;

  constructor(scope: Construct, id: string, props?: StackProps) {
    super(scope, id, props);

    this.tokens = new Table(this, "Tokens", {
      partitionKey: { name: "tokenHash", type: AttributeType.STRING },
      billingMode: BillingMode.PAY_PER_REQUEST,
      pointInTimeRecoverySpecification: { pointInTimeRecoveryEnabled: true },
      removalPolicy: RemovalPolicy.RETAIN,
    });

    const logGroup = new LogGroup(this, "AuthorizerLogs", {
      retention: RetentionDays.ONE_MONTH,
      removalPolicy: RemovalPolicy.DESTROY,
    });

    const handler = new NodejsFunction(this, "AuthorizerFunction", {
      entry: new URL("./handler.ts", import.meta.url).pathname,
      runtime: Runtime.NODEJS_22_X,
      architecture: Architecture.ARM_64,
      memorySize: 256,
      timeout: Duration.seconds(5),
      logGroup,
      environment: { TABLE_NAME: this.tokens.tableName, ACCOUNT_ID: this.account },
      bundling: { minify: true, target: "node22" },
    });
    this.tokens.grantReadData(handler);

    const authorizer = new CfnAuthorizer(this, "Authorizer", {
      authorizerName,
      authorizerFunctionArn: handler.functionArn,
      status: "ACTIVE",
      signingDisabled: true,
    });
    handler.addPermission("IotInvoke", {
      principal: new ServicePrincipal("iot.amazonaws.com"),
      sourceArn: authorizer.attrArn,
    });

    new CfnOutput(this, "AuthorizerName", { value: authorizerName });
    new CfnOutput(this, "TokensTable", { value: this.tokens.tableName });
  }
}
