import { ActionTokens } from "@beesolve/action-tokens/cdk";
import { Alarm, ComparisonOperator, TreatMissingData } from "aws-cdk-lib/aws-cloudwatch";
import { SnsAction } from "aws-cdk-lib/aws-cloudwatch-actions";
import { CfnBudget } from "aws-cdk-lib/aws-budgets";
import { Topic } from "aws-cdk-lib/aws-sns";
import { EmailSubscription } from "aws-cdk-lib/aws-sns-subscriptions";
import type { IFunction } from "aws-cdk-lib/aws-lambda";
import { CfnOutput, Duration, RemovalPolicy, Stack, type StackProps } from "aws-cdk-lib";
import { AttributeType, BillingMode, ProjectionType, Table } from "aws-cdk-lib/aws-dynamodb";
import { CfnAuthorizer } from "aws-cdk-lib/aws-iot";
import { Architecture, FunctionUrlAuthType, Runtime } from "aws-cdk-lib/aws-lambda";
import { NodejsFunction, OutputFormat } from "aws-cdk-lib/aws-lambda-nodejs";
import { ServicePrincipal } from "aws-cdk-lib/aws-iam";
import { LogGroup, RetentionDays } from "aws-cdk-lib/aws-logs";
import type { Construct } from "constructs";
import { phoneIndexName, roleIndexName } from "./credentials";

export const authorizerName = "remote-authorizer";

/**
 * Clients connect directly to the IoT data endpoint and select this authorizer by name in the MQTT
 * username. There is no CloudFront distribution and no account-wide default authorizer.
 * Tokens live in the `tokens` table as SHA-256 hashes (see scripts/issue-token.ts).
 *
 * Pairing runs on a public Lambda Function URL (`/offer`, `/redeem`). Offers are one-time action tokens.
 * docs/adr-007-pairing-transport.md describes moving it onto IoT instead.
 */
export interface RemoteStackProps extends StackProps {
  /** Receives cost and traffic alerts. Without it the stack creates no budget and no alarms. */
  readonly alertEmail?: string;
  /** Monthly budget in USD. Default 10. */
  readonly monthlyBudgetUsd?: number;
}

export class RemoteStack extends Stack {
  readonly tokens: Table;

  constructor(scope: Construct, id: string, props?: RemoteStackProps) {
    super(scope, id, props);

    this.tokens = new Table(this, "Tokens", {
      partitionKey: { name: "tokenHash", type: AttributeType.STRING },
      billingMode: BillingMode.PAY_PER_REQUEST,
      pointInTimeRecoverySpecification: { pointInTimeRecoveryEnabled: true },
      removalPolicy: RemovalPolicy.RETAIN,
    });
    this.tokens.addGlobalSecondaryIndex({
      indexName: phoneIndexName,
      partitionKey: { name: "deviceId", type: AttributeType.STRING },
      sortKey: { name: "phoneKey", type: AttributeType.STRING },
      projectionType: ProjectionType.KEYS_ONLY,
    });

    this.tokens.addGlobalSecondaryIndex({
      indexName: roleIndexName,
      partitionKey: { name: "deviceId", type: AttributeType.STRING },
      sortKey: { name: "role", type: AttributeType.STRING },
      projectionType: ProjectionType.KEYS_ONLY,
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
    this.tokens.grant(handler, "dynamodb:GetItem");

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

    const offers = new ActionTokens(this, "PairingOffers", {
      removalPolicy: RemovalPolicy.DESTROY,
      deletionProtection: false,
      pointInTimeRecoveryEnabled: false,
    });

    const pairingLogs = new LogGroup(this, "PairingLogs", {
      retention: RetentionDays.ONE_MONTH,
      removalPolicy: RemovalPolicy.DESTROY,
    });
    const pairing = new NodejsFunction(this, "PairingFunction", {
      entry: new URL("./pairing-handler.ts", import.meta.url).pathname,
      runtime: Runtime.NODEJS_22_X,
      architecture: Architecture.ARM_64,
      memorySize: 256,
      timeout: Duration.seconds(10),
      logGroup: pairingLogs,
      environment: { TABLE_NAME: this.tokens.tableName },
      bundling: { minify: true, target: "node22", format: OutputFormat.ESM, mainFields: ["module", "main"] },
    });
    offers.grantAccess(pairing);
    // Offer, redeem and revoke need no Scan, DeleteItem or batch writes.
    this.tokens.grant(pairing, "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Query");
    // Public on purpose: a phone that is not paired yet has no credential. Every request needs either an agent
    // token or a 256-bit one-time redeem key.
    const pairingUrl = pairing.addFunctionUrl({ authType: FunctionUrlAuthType.NONE });

    if (props?.alertEmail != null) {
      addAlerts({
        scope: this,
        email: props.alertEmail,
        monthlyBudgetUsd: props.monthlyBudgetUsd ?? 10,
        functions: [
          { id: "Authorizer", fn: handler, invocationsPer5Minutes: 2000 },
          { id: "Pairing", fn: pairing, invocationsPer5Minutes: 500 },
        ],
      });
    }

    new CfnOutput(this, "PairingUrl", { value: pairingUrl.url });
    new CfnOutput(this, "AuthorizerName", { value: authorizerName });
    new CfnOutput(this, "TokensTable", { value: this.tokens.tableName });
  }
}

interface AlertProps {
  readonly scope: Construct;
  readonly email: string;
  readonly monthlyBudgetUsd: number;
  readonly functions: ReadonlyArray<{ readonly id: string; readonly fn: IFunction; readonly invocationsPer5Minutes: number }>;
}

/** Both entry points are reachable without a valid credential, so a traffic spike is the early sign of abuse. */
function addAlerts(props: AlertProps): void {
  const topic = new Topic(props.scope, "AlertTopic");
  topic.addSubscription(new EmailSubscription(props.email));
  for (const { id, fn, invocationsPer5Minutes } of props.functions) {
    new Alarm(props.scope, `${id}InvocationsAlarm`, {
      metric: fn.metricInvocations({ period: Duration.minutes(5) }),
      threshold: invocationsPer5Minutes,
      evaluationPeriods: 1,
      comparisonOperator: ComparisonOperator.GREATER_THAN_THRESHOLD,
      treatMissingData: TreatMissingData.NOT_BREACHING,
    }).addAlarmAction(new SnsAction(topic));
  }
  new CfnBudget(props.scope, "MonthlyBudget", {
    budget: {
      budgetType: "COST",
      timeUnit: "MONTHLY",
      budgetLimit: { amount: props.monthlyBudgetUsd, unit: "USD" },
    },
    notificationsWithSubscribers: [
      {
        notification: { notificationType: "ACTUAL", comparisonOperator: "GREATER_THAN", threshold: 80, thresholdType: "PERCENTAGE" },
        subscribers: [{ subscriptionType: "EMAIL", address: props.email }],
      },
    ],
  });
}
