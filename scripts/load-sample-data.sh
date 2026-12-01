#!/usr/bin/env bash
# Creates and fills a small table through the Redshift Data API (producer account),
# so the Quick data source has something to show. Uses no S3 and no public access.
set -euo pipefail

REGION="${AWS_REGION_OVERRIDE:-us-west-2}"
PROFILE="${PRODUCER_AWS_PROFILE:?set PRODUCER_AWS_PROFILE}"
PREFIX="${NAME_PREFIX:-quick-rs-xaccount}"
SECRET_ARN="${ADMIN_SECRET_ARN:?set ADMIN_SECRET_ARN (terragrunt output admin_secret_arn in live/producer/redshift)}"

DATABASE="${REDSHIFT_DATABASE_NAME:-dev}"

run_sql() {
  local id status
  id=$(aws redshift-data execute-statement --workgroup-name "${PREFIX}-wg" --database "$DATABASE" \
        --secret-arn "$SECRET_ARN" --sql "$1" --profile "$PROFILE" --region "$REGION" --query Id --output text)
  for _ in $(seq 1 30); do
    status=$(aws redshift-data describe-statement --id "$id" --profile "$PROFILE" --region "$REGION" --query Status --output text)
    [[ "$status" == FINISHED ]] && return 0
    [[ "$status" == FAILED || "$status" == ABORTED ]] && { echo "SQL failed: $1"; exit 1; }
    sleep 2
  done
  echo "timeout: $1"; exit 1
}

run_sql "CREATE TABLE IF NOT EXISTS public.sales_demo (sale_id INT, region VARCHAR(20), amount DECIMAL(10,2), sold_on DATE)"
run_sql "INSERT INTO public.sales_demo VALUES (1,'EMEA',120.50,'2025-01-05'),(2,'AMER',310.00,'2025-01-06'),(3,'APAC',89.90,'2025-01-07'),(4,'EMEA',45.25,'2025-01-08')"
echo "Loaded public.sales_demo (4 rows). In Quick, create a dataset from the data source and pick the table."
