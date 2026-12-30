import { App } from "aws-cdk-lib";
import { RemoteStack } from "./stack";

const app = new App();
new RemoteStack(app, "remote", {
  env: { account: process.env["CDK_DEFAULT_ACCOUNT"], region: process.env["REMOTE_REGION"] ?? "eu-central-1" },
  alertEmail: process.env["REMOTE_ALERT_EMAIL"] || undefined,
  tags: { project: "remote" },
});
