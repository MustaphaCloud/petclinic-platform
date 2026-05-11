#!/usr/bin/env bash
# bootstrap-state.sh — provision the S3 bucket and DynamoDB table for Terraform remote state.
#
# Run once before `terraform init`. Safe to run multiple times (idempotent).
#
# Usage:
#   ./scripts/bootstrap-state.sh [--region us-east-1]
#
# Prerequisites: AWS CLI configured with credentials that have S3 and DynamoDB permissions.

set -euo pipefail

REGION="us-east-1"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --region)
      REGION="$2"
      shift 2
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      echo "Usage: $0 [--region REGION]" >&2
      exit 1
      ;;
  esac
done

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
BUCKET_NAME="petclinic-terraform-state-${ACCOUNT_ID}"
TABLE_NAME="petclinic-terraform-locks"

echo "================================================================"
echo "  Bootstrap Terraform State Backend"
echo "================================================================"
echo "  Region:         ${REGION}"
echo "  Account ID:     ${ACCOUNT_ID}"
echo "  S3 Bucket:      ${BUCKET_NAME}"
echo "  DynamoDB Table: ${TABLE_NAME}"
echo "================================================================"
echo

# ---------------------------------------------------------------------------
# S3 bucket
# ---------------------------------------------------------------------------
if aws s3api head-bucket --bucket "${BUCKET_NAME}" --region "${REGION}" 2>/dev/null; then
  echo "[OK] S3 bucket already exists: ${BUCKET_NAME}"
else
  echo "[+] Creating S3 bucket: ${BUCKET_NAME}"
  if [[ "${REGION}" == "us-east-1" ]]; then
    aws s3api create-bucket \
      --bucket "${BUCKET_NAME}" \
      --region "${REGION}"
  else
    aws s3api create-bucket \
      --bucket "${BUCKET_NAME}" \
      --region "${REGION}" \
      --create-bucket-configuration LocationConstraint="${REGION}"
  fi
  echo "[OK] Bucket created."
fi

echo "[+] Enabling versioning..."
aws s3api put-bucket-versioning \
  --bucket "${BUCKET_NAME}" \
  --versioning-configuration Status=Enabled
echo "[OK] Versioning enabled."

echo "[+] Enabling SSE-S3 encryption..."
aws s3api put-bucket-encryption \
  --bucket "${BUCKET_NAME}" \
  --server-side-encryption-configuration '{
    "Rules": [{
      "ApplyServerSideEncryptionByDefault": {
        "SSEAlgorithm": "AES256"
      },
      "BucketKeyEnabled": true
    }]
  }'
echo "[OK] Encryption enabled (AES256)."

echo "[+] Blocking all public access..."
aws s3api put-public-access-block \
  --bucket "${BUCKET_NAME}" \
  --public-access-block-configuration \
    "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
echo "[OK] All public access blocked."

# ---------------------------------------------------------------------------
# DynamoDB table
# ---------------------------------------------------------------------------
if aws dynamodb describe-table --table-name "${TABLE_NAME}" --region "${REGION}" \
    --query 'Table.TableName' --output text 2>/dev/null | grep -q "${TABLE_NAME}"; then
  echo "[OK] DynamoDB table already exists: ${TABLE_NAME}"
else
  echo "[+] Creating DynamoDB table: ${TABLE_NAME}"
  aws dynamodb create-table \
    --table-name "${TABLE_NAME}" \
    --attribute-definitions AttributeName=LockID,AttributeType=S \
    --key-schema AttributeName=LockID,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST \
    --region "${REGION}"

  echo "[+] Waiting for table to become ACTIVE..."
  aws dynamodb wait table-exists \
    --table-name "${TABLE_NAME}" \
    --region "${REGION}"
  echo "[OK] DynamoDB table created and active."
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo
echo "================================================================"
echo "  Bootstrap complete!"
echo "================================================================"
echo
echo "  Next step: update backend.tf in each environment with:"
echo
echo "    bucket         = \"${BUCKET_NAME}\""
echo "    region         = \"${REGION}\""
echo "    dynamodb_table = \"${TABLE_NAME}\""
echo
echo "  Then run: terraform init"
echo "================================================================"
