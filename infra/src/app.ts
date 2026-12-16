import { App } from "aws-cdk-lib";
import { RemoteStack } from "./stack";

const app = new App();
new RemoteStack(app, "remote", {
  env: { account: process.env["CDK_DEFAULT_ACCOUNT"], region: "eu-central-1" },
  tags: { project: "remote" },
});
