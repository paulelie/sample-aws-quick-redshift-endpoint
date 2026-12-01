#!/usr/bin/env bash
# Read-only checks of the cross-account connectivity after `terragrunt run --all apply`.
# Reads the same settings as Terragrunt (env vars, with the defaults of env.hcl).
set -euo pipefail

REGION="${AWS_REGION_OVERRIDE:-us-west-2}"
PRODUCER_PROFILE="${PRODUCER_AWS_PROFILE:?set PRODUCER_AWS_PROFILE}"
PRODUCER_ACCOUNT="${PRODUCER_AWS_ACCOUNT_ID:?set PRODUCER_AWS_ACCOUNT_ID}"
CONSUMER_PROFILE="${CONSUMER_AWS_PROFILE:?set CONSUMER_AWS_PROFILE}"
CONSUMER_ACCOUNT="${CONSUMER_AWS_ACCOUNT_ID:?set CONSUMER_AWS_ACCOUNT_ID}"
PREFIX="${NAME_PREFIX:-quick-rs-xaccount}"

check_account() {
  local profile=$1 expected=$2 actual
  actual=$(aws sts get-caller-identity --profile "$profile" --query Account --output text)
  [[ "$actual" == "$expected" ]] || { echo "FAIL: profile $profile is in $actual, expected $expected"; exit 1; }
  echo "ok   profile $profile -> $actual"
}

check_account "$PRODUCER_PROFILE" "$PRODUCER_ACCOUNT"
check_account "$CONSUMER_PROFILE" "$CONSUMER_ACCOUNT"

echo "--- producer: workgroup and grant"
aws redshift-serverless get-workgroup --workgroup-name "${PREFIX}-wg" \
  --profile "$PRODUCER_PROFILE" --region "$REGION" \
  --query 'workgroup.[status,publiclyAccessible,endpoint.address]' --output text
aws redshift-serverless get-resource-policy \
  --resource-arn "$(aws redshift-serverless get-workgroup --workgroup-name "${PREFIX}-wg" --profile "$PRODUCER_PROFILE" --region "$REGION" --query workgroup.workgroupArn --output text)" \
  --profile "$PRODUCER_PROFILE" --region "$REGION" --query 'resourcePolicy.policy' --output text | head -c 600; echo

echo "--- consumer: Redshift-managed VPC endpoint"
aws redshift-serverless get-endpoint-access --endpoint-name "${PREFIX}-endpoint" \
  --profile "$CONSUMER_PROFILE" --region "$REGION" \
  --query 'endpoint.[endpointStatus,address,port,vpcEndpoint.vpcEndpointId,vpcEndpoint.vpcId]' --output text

echo "--- consumer: Quick VPC connection and data source"
aws quicksight describe-vpc-connection --aws-account-id "$CONSUMER_ACCOUNT" \
  --vpc-connection-id "${PREFIX}-vpc-connection" \
  --profile "$CONSUMER_PROFILE" --region "$REGION" \
  --query 'VPCConnection.[Status,AvailabilityStatus]' --output text
aws quicksight describe-data-source --aws-account-id "$CONSUMER_ACCOUNT" \
  --data-source-id "${PREFIX}-redshift" \
  --profile "$CONSUMER_PROFILE" --region "$REGION" \
  --query 'DataSource.[Status,ErrorInfo.Message]' --output text

echo "Expect: workgroup AVAILABLE/False, endpoint ACTIVE, VPC connection CREATION_SUCCESSFUL/AVAILABLE, data source CREATION_SUCCESSFUL."
