#!/usr/bin/env bash
# Deploys the spike authorizer in eu-central-1. Idempotent. Writes secrets to infra/spike/.spike-env (gitignored).
set -euo pipefail
source "$(dirname "$0")/common.sh"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
TAGS_IAM='Key=project,Value=remote Key=purpose,Value=spike'

if [ -f "$ENVFILE" ]; then source "$ENVFILE"; else
  SPIKE_TOKEN=$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32)
  umask 077
  printf 'SPIKE_TOKEN=%s\nSPIKE_ENDPOINT=%s\nSPIKE_AUTHORIZER=%s\nSPIKE_DEVICE_ID=spike-device\n' "$SPIKE_TOKEN" "$ENDPOINT" "$NAME" > "$ENVFILE"
fi

(cd "$DIR" && bun build handler.ts --target=node --format=cjs --outfile=dist/handler.js >/dev/null && cd dist && rm -f handler.zip && zip -q handler.zip handler.js)

if ! aws iam get-role --role-name "$ROLE" >/dev/null 2>&1; then
  aws iam create-role --role-name "$ROLE" --tags $TAGS_IAM \
    --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
  aws iam attach-role-policy --role-name "$ROLE" --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  sleep 10
fi
ROLE_ARN=$(aws iam get-role --role-name "$ROLE" --query Role.Arn --output text)
ENVJSON="Variables={SPIKE_TOKEN=$SPIKE_TOKEN,SPIKE_ACCOUNT=$ACCOUNT,SPIKE_REGION=eu-central-1,SPIKE_DEVICE_ID=spike-device}"

if aws lambda get-function --function-name "$NAME" >/dev/null 2>&1; then
  aws lambda update-function-code --function-name "$NAME" --zip-file "fileb://$DIR/dist/handler.zip" >/dev/null
  aws lambda wait function-updated --function-name "$NAME"
  aws lambda update-function-configuration --function-name "$NAME" --environment "$ENVJSON" >/dev/null
else
  aws lambda create-function --function-name "$NAME" --runtime nodejs22.x --handler handler.handler \
    --role "$ROLE_ARN" --zip-file "fileb://$DIR/dist/handler.zip" --timeout 5 --environment "$ENVJSON" \
    --tags project=remote,purpose=spike >/dev/null
  aws lambda wait function-active --function-name "$NAME"
fi
FN_ARN=$(aws lambda get-function --function-name "$NAME" --query Configuration.FunctionArn --output text)

if ! aws iot describe-authorizer --authorizer-name "$NAME" >/dev/null 2>&1; then
  aws iot create-authorizer --authorizer-name "$NAME" --authorizer-function-arn "$FN_ARN" \
    --status ACTIVE --signing-disabled --tags Key=project,Value=remote Key=purpose,Value=spike >/dev/null
fi
AUTH_ARN=$(aws iot describe-authorizer --authorizer-name "$NAME" --query authorizerDescription.authorizerArn --output text)
if ! aws lambda get-policy --function-name "$NAME" --query Policy --output text 2>/dev/null | grep -q iot-invoke; then
  aws lambda add-permission --function-name "$NAME" --statement-id iot-invoke --action lambda:InvokeFunction \
    --principal iot.amazonaws.com --source-arn "$AUTH_ARN" >/dev/null
fi

if [ "${1:-}" = "--default" ]; then
  # Changes authentication for every IoT connection in the account that names no authorizer.
  if [ "${CONFIRM_ACCOUNT_WIDE_DEFAULT:-}" != "$ACCOUNT" ]; then
    echo "refusing --default: set CONFIRM_ACCOUNT_WIDE_DEFAULT=$ACCOUNT to confirm an account-wide change" >&2
    exit 1
  fi
  aws iot set-default-authorizer --authorizer-name "$NAME" >/dev/null
fi
echo "deployed: $NAME ($AUTH_ARN); secrets in $ENVFILE"
