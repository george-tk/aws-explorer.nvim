#!/usr/bin/env bash
set -euo pipefail

export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:4566}"
export AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-test}"
export AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-test}"
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
export AWS_PAGER=""

echo "Waiting for Floci at $AWS_ENDPOINT_URL ..."
for _ in $(seq 1 30); do
  if aws s3api list-buckets >/dev/null 2>&1; then
    break
  fi
  sleep 0.5
done

aws s3api list-buckets >/dev/null

mkbucket() {
  local name="$1"
  aws s3api head-bucket --bucket "$name" >/dev/null 2>&1 || aws s3api create-bucket --bucket "$name" >/dev/null
}

mkbucket "app-assets"
mkbucket "analytics-logs"
mkbucket "data-lake-exports-eu-west-2"
mkbucket "billing-reconciliation-archive"
mkbucket "empty-sandbox"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat >"$tmp/config.json" <<'EOF'
{
  "env": "local-floci",
  "feature_flags": {
    "s3_table_browser": true,
    "live_edit": true
  },
  "max_page_size": 1000
}
EOF

cat >"$tmp/README.md" <<'EOF'
# App Assets

Sample Markdown file stored in Floci S3 for `aws-explorer.nvim` testing.
EOF

cat >"$tmp/2026-12-01.log" <<'EOF'
2026-12-01T10:00:00Z INFO  server started on :8080
2026-12-01T10:01:12Z WARN  cache miss for key=user:42
2026-12-01T10:02:05Z ERROR timeout connecting to upstream
EOF

cat >"$tmp/users.csv" <<'EOF'
id,name,role
1,alice,admin
2,bob,developer
3,charlie,viewer
EOF

cat >"$tmp/manifest.json" <<'EOF'
{
  "dataset": "orders-reconciliation",
  "region": "eu-west-2",
  "partitions": 42,
  "format": "parquet.gz",
  "generated_at": "2026-12-06T08:14:22Z"
}
EOF

cat >"$tmp/pipeline.yaml" <<'EOF'
pipeline: orders-etl-daily
schedule: "0 2 * * *"
retries: 3
destination: s3://data-lake-exports-eu-west-2/curated/orders/
EOF

cat >"$tmp/query.sql" <<'EOF'
SELECT date_trunc('day', created_at) AS day, count(*) AS orders, sum(total_gbp) AS revenue
FROM orders
WHERE status = 'SETTLED'
GROUP BY 1
ORDER BY 1 DESC;
EOF

# Generate realistic varying-size payloads to showcase Size & Last Modified sorting
dd if=/dev/zero bs=1024 count=64 2>/dev/null | tr '\0' 'A' >"$tmp/medium_64kb.csv"
dd if=/dev/zero bs=1024 count=512 2>/dev/null | tr '\0' 'B' >"$tmp/large_512kb.parquet.gz"
dd if=/dev/zero bs=1024 count=2048 2>/dev/null | tr '\0' 'C' >"$tmp/huge_2mb.tar.gz"

# app-assets
aws s3 cp "$tmp/config.json" s3://app-assets/config/app.json --quiet
aws s3 cp "$tmp/pipeline.yaml" s3://app-assets/config/environments/production-eu-west-2-service-mesh-overrides.yaml --quiet
aws s3 cp "$tmp/README.md" s3://app-assets/README.md --quiet
aws s3 cp "$tmp/users.csv" s3://app-assets/exports/users.csv --quiet
aws s3 cp "$tmp/medium_64kb.csv" s3://app-assets/exports/2026-12-06_customer-entitlements-full-snapshot-eu-west-2.csv --quiet

# analytics-logs
aws s3 cp "$tmp/2026-12-01.log" s3://analytics-logs/logs/2026/12/2026-12-01.log --quiet
aws s3 cp "$tmp/2026-12-01.log" s3://analytics-logs/logs/2026/12/2026-12-05_api-gateway-access-eu-west-2-shard-001.log --quiet
aws s3 cp "$tmp/medium_64kb.csv" s3://analytics-logs/logs/2026/12/2026-12-06_checkout-service-structured-errors-consolidated.log --quiet
aws s3 cp "$tmp/huge_2mb.tar.gz" s3://analytics-logs/archives/2026-11_monthly-cloudtrail-audit-bundle-eu-west-2.tar.gz --quiet

# data-lake-exports-eu-west-2 (long filenames + nested folders + mixed sizes)
aws s3 cp "$tmp/manifest.json" s3://data-lake-exports-eu-west-2/curated/orders/2026/12/manifest.json --quiet
aws s3 cp "$tmp/large_512kb.parquet.gz" s3://data-lake-exports-eu-west-2/curated/orders/2026/12/2026-12-06_eu-west-2_orders-reconciliation-export-part-00001.parquet.gz --quiet
aws s3 cp "$tmp/medium_64kb.csv" s3://data-lake-exports-eu-west-2/curated/orders/2026/12/2026-12-06_eu-west-2_orders-reconciliation-export-part-00002.parquet.gz --quiet
aws s3 cp "$tmp/huge_2mb.tar.gz" s3://data-lake-exports-eu-west-2/curated/orders/2026/12/2026-12-06_eu-west-2_orders-full-backfill-compressed-bundle.tar.gz --quiet
aws s3 cp "$tmp/query.sql" s3://data-lake-exports-eu-west-2/curated/orders/2026/12/daily-settlement-reconciliation-verification-query.sql --quiet
aws s3 cp "$tmp/pipeline.yaml" s3://data-lake-exports-eu-west-2/pipelines/orders-etl-daily-eu-west-2-v4-production.yaml --quiet
aws s3 cp "$tmp/users.csv" s3://data-lake-exports-eu-west-2/raw/incoming/2026-12-06_partner-webhook-events-batch-0042.csv --quiet

# billing-reconciliation-archive
aws s3 cp "$tmp/manifest.json" s3://billing-reconciliation-archive/invoices/2026/q4/2026-q4-enterprise-billing-summary-manifest.json --quiet
aws s3 cp "$tmp/large_512kb.parquet.gz" s3://billing-reconciliation-archive/invoices/2026/q4/2026-12-06_stripe-payout-ledger-reconciliation-report-gbp.parquet.gz --quiet
aws s3 cp "$tmp/medium_64kb.csv" s3://billing-reconciliation-archive/invoices/2026/q4/2026-12-06_vat-moss-eu-compliance-export-detailed.csv --quiet
aws s3 cp "$tmp/huge_2mb.tar.gz" s3://billing-reconciliation-archive/snapshots/2026-11-30_end-of-month-glacier-compliance-archive-eu-west-2.tar.gz --quiet

echo "Seeded Floci buckets:"
aws s3 ls

# SQS mock queues + messages
mkqueue() {
  local name="$1"
  shift
  aws sqs get-queue-url --queue-name "$name" --query QueueUrl --output text 2>/dev/null \
    || aws sqs create-queue --queue-name "$name" "$@" --query QueueUrl --output text
}

dlq_url="$(mkqueue "orders-events-dev-dlq")"
dlq_arn="$(aws sqs get-queue-attributes --queue-url "$dlq_url" --attribute-names QueueArn --query Attributes.QueueArn --output text)"
orders_url="$(mkqueue "orders-events-dev" --attributes "{\"RedrivePolicy\":\"{\\\"deadLetterTargetArn\\\":\\\"$dlq_arn\\\",\\\"maxReceiveCount\\\":\\\"3\\\"}\"}")"
fifo_url="$(mkqueue "payments-settlement.fifo" --attributes FifoQueue=true,ContentBasedDeduplication=true)"

aws sqs send-message --queue-url "$orders_url" \
  --message-body '{"event":"order.created","orderId":"ord-1001","customer":"alice","currency":"GBP","items":[{"sku":"WIDGET-1","qty":2,"price":14.50}],"total":29.00}' \
  --message-attributes '{"source":{"DataType":"String","StringValue":"checkout-api"}}' >/dev/null

aws sqs send-message --queue-url "$orders_url" \
  --message-body '{"event":"order.dispatched","orderId":"ord-1002","carrier":"dpd","trackingNumber":"DPD-UK-8841290","warehouse":"eu-west-2a"}' \
  --message-attributes '{"source":{"DataType":"String","StringValue":"fulfilment-worker"}}' >/dev/null

aws sqs send-message --queue-url "$orders_url" \
  --message-body '{"event":"refund.requested","orderId":"ord-0994","reason":"damaged_in_transit","amount":42.00,"currency":"GBP"}' >/dev/null

aws sqs send-message --queue-url "$dlq_url" \
  --message-body '{"event":"order.failed","orderId":"ord-0912","error":"downstream_payment_timeout","attempts":3}' >/dev/null

aws sqs send-message --queue-url "$fifo_url" \
  --message-group-id "settlement-batch-1" \
  --message-body '{"event":"payout.settled","payoutId":"po-5501","merchantId":"m-42","netAmount":1240.80,"currency":"GBP"}' >/dev/null

echo "Seeded Floci SQS queues:"
aws sqs list-queues --query QueueUrls --output table

# Secrets Manager mock secrets (hierarchical '/' folders + flat + JSON + plaintext)
mksecret() {
  local name="$1"
  local desc="$2"
  local val="$3"
  if aws secretsmanager describe-secret --secret-id "$name" >/dev/null 2>&1; then
    aws secretsmanager put-secret-value --secret-id "$name" --secret-string "$val" >/dev/null
  else
    aws secretsmanager create-secret --name "$name" --description "$desc" --secret-string "$val" >/dev/null
  fi
}

mksecret "prod/database/orders-rds-credentials" \
  "Primary PostgreSQL credentials for orders service" \
  '{"engine":"postgres","host":"orders-prod.cluster-abc123.eu-west-2.rds.amazonaws.com","port":5432,"username":"orders_app","password":"mock-rds-password-9f8a7b","dbname":"orders"}'

mksecret "prod/payments/stripe-api-key" \
  "Stripe live API keys and webhook secret" \
  '{"publishable_key":"pk_test_mock_51AbCdEf","secret_key":"sk_test_mock_99ZyXwVu","webhook_secret":"whsec_mock_44332211"}'

mksecret "prod/auth/jwt-signing-key" \
  "HMAC-SHA256 signing key for auth tokens" \
  "mock-jwt-signing-secret-a1b2c3d4e5f6g7h8i9j0"

mksecret "staging/webhooks/slack-bot-token" \
  "Slack bot credentials for staging deploy alerts" \
  '{"bot_token":"xoxb-mock-123456-abcdef","signing_secret":"mock-slack-signing-778899","channel":"#deploys-staging"}'

mksecret "dev/feature-flags/overrides" \
  "Local developer feature flag overrides" \
  '{"new_checkout":true,"dark_mode":true,"rate_limit":500}'

mksecret "standalone-api-token" \
  "Root-level plaintext API token for partner integration" \
  "mock-partner-api-token-xyz-987654"

echo "Seeded Floci Secrets Manager secrets:"
aws secretsmanager list-secrets --query 'SecretList[].Name' --output table
