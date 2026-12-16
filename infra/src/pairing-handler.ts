import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import { DynamoDBDocumentClient } from "@aws-sdk/lib-dynamodb";
import { ActionTokensClient } from "@beesolve/action-tokens/sdk";
import { asHttpV2Handler } from "@beesolve/lambda-fetch-api";
import { tokensTable } from "./credentials";
import { actionTokenOffers } from "./offers";
import { createPairingService } from "./pairing";
import { createPairingApp } from "./pairing-app";
import { hashToken } from "./token";

const tableName = process.env["TABLE_NAME"] ?? "";
const documents = DynamoDBDocumentClient.from(new DynamoDBClient({}));

const service = createPairingService({
  offers: actionTokenOffers(new ActionTokensClient({ dynamoDbClient: documents })),
  credentials: tokensTable({ client: documents, tableName }),
  hash: hashToken,
});

/** Lambda Function URL entry point. Function URL events use the API Gateway v2 payload format. */
export const handler = asHttpV2Handler(createPairingApp(service));
