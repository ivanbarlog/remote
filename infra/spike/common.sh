# shellcheck shell=bash
export AWS_REGION=eu-central-1 AWS_DEFAULT_REGION=eu-central-1
NAME=remote-spike-authorizer
ROLE=remote-spike-authorizer-role
ENDPOINT=a14g35njrk5yfg-ats.iot.eu-central-1.amazonaws.com
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENVFILE="$DIR/.spike-env"
