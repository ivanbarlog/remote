import { describe, expect, test } from "bun:test";
import { App } from "aws-cdk-lib";
import { Match, Template } from "aws-cdk-lib/assertions";
import { RemoteStack } from "../src/stack";

function synth(): Template {
  // Skip esbuild bundling: the assertions only need the resource graph.
  const app = new App({ context: { "aws:cdk:bundling-stacks": [] } });
  const stack = new RemoteStack(app, "remote-test", { env: { account: "123456789012", region: "eu-central-1" } });
  return Template.fromStack(stack);
}

describe("RemoteStack", () => {
  const template = synth();

  test("creates an active authorizer without signing and no default authorizer", () => {
    template.hasResourceProperties("AWS::IoT::Authorizer", {
      AuthorizerName: "remote-authorizer",
      Status: "ACTIVE",
      SigningDisabled: true,
    });
    template.resourceCountIs("AWS::IoT::DomainConfiguration", 0);
    template.resourceCountIs("AWS::CloudFront::Distribution", 0);
  });

  test("only IoT, scoped to this authorizer, may invoke the function", () => {
    template.hasResourceProperties("AWS::Lambda::Permission", {
      Action: "lambda:InvokeFunction",
      Principal: "iot.amazonaws.com",
      SourceArn: Match.anyValue(),
    });
  });

  test("tokens table is keyed by hash, on-demand, retained and recoverable", () => {
    template.hasResource("AWS::DynamoDB::Table", {
      Properties: {
        KeySchema: [{ AttributeName: "tokenHash", KeyType: "HASH" }],
        BillingMode: "PAY_PER_REQUEST",
        PointInTimeRecoverySpecification: { PointInTimeRecoveryEnabled: true },
      },
      DeletionPolicy: "Retain",
    });
  });

  test("the authorizer can read the tokens table but not write it", () => {
    const authorizerRole = Object.entries(template.findResources("AWS::IAM::Role")).find(([id]) => id.startsWith("AuthorizerFunction"));
    expect(authorizerRole).toBeDefined();
    const policies = Object.values(template.findResources("AWS::IAM::Policy")).filter((policy) =>
      JSON.stringify(policy.Properties.Roles).includes(authorizerRole?.[0] ?? "none"),
    );
    const actions = policies.flatMap((policy) =>
      (policy.Properties.PolicyDocument.Statement as Array<{ Action: string | string[] }>).flatMap((statement) => statement.Action),
    );
    expect(actions).toContain("dynamodb:GetItem");
    expect(actions).not.toContain("dynamodb:PutItem");
    expect(actions).not.toContain("dynamodb:*");
  });

  test("tokens table has the device and phone key index", () => {
    template.hasResourceProperties("AWS::DynamoDB::Table", {
      GlobalSecondaryIndexes: Match.arrayWith([
        {
          IndexName: "byDevicePhone",
          KeySchema: [
            { AttributeName: "deviceId", KeyType: "HASH" },
            { AttributeName: "phoneKey", KeyType: "RANGE" },
          ],
          Projection: { ProjectionType: "KEYS_ONLY" },
        },
      ]),
    });
  });

  test("tokens table has the device and role index", () => {
    template.hasResourceProperties("AWS::DynamoDB::Table", {
      GlobalSecondaryIndexes: Match.arrayWith([Match.objectLike({ IndexName: "byDeviceRole" })]),
    });
  });

  const tokensLogicalId = Object.keys(template.findResources("AWS::DynamoDB::Table")).find((id) => id.startsWith("Tokens")) ?? "none";

  test("no function can scan or delete in the tokens table", () => {
    const actions = Object.values(template.findResources("AWS::IAM::Policy")).flatMap((policy) =>
      (policy.Properties.PolicyDocument.Statement as Array<{ Action: string | string[]; Resource: unknown }>)
        .filter((statement) => JSON.stringify(statement.Resource).includes(`"${tokensLogicalId}"`))
        .flatMap((statement) => statement.Action),
    );
    expect(actions).toContain("dynamodb:Query");
    expect(actions).not.toContain("dynamodb:Scan");
    expect(actions).not.toContain("dynamodb:DeleteItem");
    expect(actions).not.toContain("dynamodb:BatchWriteItem");
  });

  test("no budget or alarms without an alert email", () => {
    template.resourceCountIs("AWS::Budgets::Budget", 0);
    template.resourceCountIs("AWS::CloudWatch::Alarm", 0);
  });

  test("an alert email adds a budget, a topic and an alarm per function", () => {
    const app = new App({ context: { "aws:cdk:bundling-stacks": [] } });
    const stack = new RemoteStack(app, "remote-alerts", {
      env: { account: "123456789012", region: "eu-central-1" },
      alertEmail: "owner@example.com",
    });
    const alerts = Template.fromStack(stack);
    alerts.resourceCountIs("AWS::Budgets::Budget", 1);
    alerts.resourceCountIs("AWS::CloudWatch::Alarm", 2);
    alerts.hasResourceProperties("AWS::SNS::Subscription", { Protocol: "email", Endpoint: "owner@example.com" });
  });

  test("pairing is a public Function URL with no IAM auth", () => {
    template.hasResourceProperties("AWS::Lambda::Url", { AuthType: "NONE" });
    template.hasOutput("PairingUrl", {});
  });
});
