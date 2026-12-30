# shellcheck shell=bash
export AWS_REGION=eu-central-1 AWS_DEFAULT_REGION=eu-central-1
NAME=remote-spike-authorizer
ROLE=remote-spike-authorizer-role
ENDPOINT="${SPIKE_ENDPOINT:-$(aws iot describe-endpoint --endpoint-type iot:Data-ATS --query endpointAddress --output text)}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENVFILE="$DIR/.spike-env"
