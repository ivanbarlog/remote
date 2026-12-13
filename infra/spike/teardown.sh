#!/usr/bin/env bash
# Removes all spike resources. Idempotent. Use --dry-run to list only.
set -uo pipefail
source "$(dirname "$0")/common.sh"
DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
FAILED=0
run() {
  if [ $DRY = 1 ]; then echo "[dry-run] $*"; return; fi
  local err
  if ! err=$("$@" 2>&1 >/dev/null); then FAILED=1; echo "  FAILED: $* -> $err" >&2; fi
}
exists() { "$@" >/dev/null 2>&1; }

echo "Resources (region eu-central-1):"
if exists aws iot describe-default-authorizer && [ "$(aws iot describe-default-authorizer --query authorizerDescription.authorizerName --output text 2>/dev/null)" = "$NAME" ]; then
  echo "  default authorizer setting -> $NAME"
  run aws iot clear-default-authorizer
fi
if exists aws iot describe-authorizer --authorizer-name "$NAME"; then
  echo "  iot authorizer $NAME"
  run aws iot update-authorizer --authorizer-name "$NAME" --status INACTIVE
  run aws iot delete-authorizer --authorizer-name "$NAME"
fi
if exists aws lambda get-function --function-name "$NAME"; then
  echo "  lambda $NAME"; run aws lambda delete-function --function-name "$NAME"
fi
if exists aws iam get-role --role-name "$ROLE"; then
  echo "  iam role $ROLE"
  run aws iam detach-role-policy --role-name "$ROLE" --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  run aws iam delete-role --role-name "$ROLE"
fi
if exists aws logs describe-log-groups --log-group-name-prefix "/aws/lambda/$NAME"; then
  n=$(aws logs describe-log-groups --log-group-name-prefix "/aws/lambda/$NAME" --query 'length(logGroups)' --output text)
  if [ "$n" != "0" ]; then echo "  log group /aws/lambda/$NAME"; run aws logs delete-log-group --log-group-name "/aws/lambda/$NAME"; fi
fi
if [ -f "$ENVFILE" ]; then echo "  local $ENVFILE"; [ $DRY = 1 ] || rm -f "$ENVFILE"; fi
[ $DRY = 1 ] || rm -rf "$DIR/dist"
if [ $FAILED = 1 ]; then echo "finished with failures, re-run after fixing the errors above" >&2; exit 1; fi
echo "done"
