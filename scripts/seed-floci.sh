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

# EC2 mock instances, Security Groups, and CloudWatch metrics
web_sg="$(aws ec2 describe-security-groups --filters Name=group-name,Values=web-prod-sg --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null || true)"
if [ -z "$web_sg" ] || [ "$web_sg" = "None" ]; then
  web_sg="$(aws ec2 create-security-group --group-name web-prod-sg --description "Production web ingress (HTTPS + SSM)" --query GroupId --output text)"
  aws ec2 authorize-security-group-ingress --group-id "$web_sg" --protocol tcp --port 443 --cidr 0.0.0.0/0 >/dev/null 2>&1 || true
  aws ec2 authorize-security-group-ingress --group-id "$web_sg" --protocol tcp --port 80 --cidr 0.0.0.0/0 >/dev/null 2>&1 || true
fi

db_sg="$(aws ec2 describe-security-groups --filters Name=group-name,Values=internal-db-sg --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null || true)"
if [ -z "$db_sg" ] || [ "$db_sg" = "None" ]; then
  db_sg="$(aws ec2 create-security-group --group-name internal-db-sg --description "Internal PostgreSQL access from web tier" --query GroupId --output text)"
  aws ec2 authorize-security-group-ingress --group-id "$db_sg" --protocol tcp --port 5432 --cidr 10.0.0.0/16 >/dev/null 2>&1 || true
fi

mkinstance() {
  local name="$1"
  local itype="$2"
  local sg="$3"
  local existing
  existing="$(aws ec2 describe-instances --filters "Name=tag:Name,Values=$name" "Name=instance-state-name,Values=running,stopped,pending" --query 'Reservations[0].Instances[0].InstanceId' --output text 2>/dev/null || true)"
  if [ -n "$existing" ] && [ "$existing" != "None" ]; then
    echo "$existing"
    return
  fi
  aws ec2 run-instances \
    --image-id ami-0123456789abcdef0 \
    --instance-type "$itype" \
    --security-group-ids "$sg" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$name},{Key=Environment,Value=local-floci}]" \
    --query 'Instances[0].InstanceId' --output text
}

web_id="$(mkinstance "web-prod-01" "t3.medium" "$web_sg")"
worker_id="$(mkinstance "worker-staging-01" "c6i.large" "$web_sg")"
bastion_id="$(mkinstance "bastion-dev-01" "t3.micro" "$db_sg")"

# Seed realistic 1-hour CloudWatch metrics (AWS/EC2 + CWAgent) for web-prod-01
now_epoch="$(date -u +%s)"
cpu_vals=(24 28 31 35 42 58 72 64 51 44 39 46 53 61 48 41 37 43 49 55)
mem_vals=(54 55 56 58 60 63 66 65 62 61 60 61 62 64 63 62 61 62 63 64)
net_in_vals=(120000 185000 240000 310000 490000 620000 580000 410000 320000 290000 270000 350000 430000 510000 390000 310000 280000 340000 420000 460000)
net_out_vals=(80000 120000 160000 210000 330000 440000 410000 280000 220000 190000 180000 240000 290000 350000 260000 210000 190000 230000 280000 310000)

for idx in "${!cpu_vals[@]}"; do
  offset=$(( (19 - idx) * 180 ))
  ts="$(date -u -d "@$((now_epoch - offset))" +%Y-%m-%dT%H:%M:%SZ)"
  aws cloudwatch put-metric-data --namespace AWS/EC2 --metric-data \
    "[{\"MetricName\":\"CPUUtilization\",\"Dimensions\":[{\"Name\":\"InstanceId\",\"Value\":\"$web_id\"}],\"Timestamp\":\"$ts\",\"Value\":${cpu_vals[$idx]},\"Unit\":\"Percent\"},{\"MetricName\":\"NetworkIn\",\"Dimensions\":[{\"Name\":\"InstanceId\",\"Value\":\"$web_id\"}],\"Timestamp\":\"$ts\",\"Value\":${net_in_vals[$idx]},\"Unit\":\"Bytes\"},{\"MetricName\":\"NetworkOut\",\"Dimensions\":[{\"Name\":\"InstanceId\",\"Value\":\"$web_id\"}],\"Timestamp\":\"$ts\",\"Value\":${net_out_vals[$idx]},\"Unit\":\"Bytes\"},{\"MetricName\":\"StatusCheckFailed\",\"Dimensions\":[{\"Name\":\"InstanceId\",\"Value\":\"$web_id\"}],\"Timestamp\":\"$ts\",\"Value\":0,\"Unit\":\"Count\"}]" >/dev/null 2>&1 || true
  aws cloudwatch put-metric-data --namespace CWAgent --metric-data \
    "[{\"MetricName\":\"mem_used_percent\",\"Dimensions\":[{\"Name\":\"InstanceId\",\"Value\":\"$web_id\"}],\"Timestamp\":\"$ts\",\"Value\":${mem_vals[$idx]},\"Unit\":\"Percent\"}]" >/dev/null 2>&1 || true
done

echo "Seeded Floci EC2 instances:"
aws ec2 describe-instances --query 'Reservations[].Instances[].[InstanceId,InstanceType,State.Name,Tags[?Key==`Name`].Value|[0]]' --output table

# CloudWatch Logs (JSON, logfmt, and text formats) + Alarms
mklog() {
  local group="$1"
  local stream="$2"
  local retention="$3"
  aws logs create-log-group --log-group-name "$group" >/dev/null 2>&1 || true
  if [ -n "$retention" ] && [ "$retention" != "0" ]; then
    aws logs put-retention-policy --log-group-name "$group" --retention-in-days "$retention" >/dev/null 2>&1 || true
  fi
  aws logs create-log-stream --log-group-name "$group" --log-stream-name "$stream" >/dev/null 2>&1 || true
}

now_ms=$(( $(date -u +%s) * 1000 ))

mklog "/aws/lambda/orders-processor" "2026/12/06/[\$LATEST]a1b2c3d4" "30"
aws logs put-log-events --log-group-name "/aws/lambda/orders-processor" --log-stream-name "2026/12/06/[\$LATEST]a1b2c3d4" --log-events \
  "timestamp=$((now_ms - 120000)),message={\"timestamp\":\"2026-12-06T21:40:01Z\",\"level\":\"INFO\",\"service\":\"orders-processor\",\"orderId\":\"ord-1001\",\"duration_ms\":42,\"message\":\"Order validated and queued\"}" \
  "timestamp=$((now_ms - 90000)),message={\"timestamp\":\"2026-12-06T21:40:31Z\",\"level\":\"WARN\",\"service\":\"orders-processor\",\"orderId\":\"ord-1002\",\"duration_ms\":890,\"message\":\"Stripe retry attempt 1 of 3\"}" \
  "timestamp=$((now_ms - 60000)),message={\"timestamp\":\"2026-12-06T21:41:01Z\",\"level\":\"ERROR\",\"service\":\"orders-processor\",\"orderId\":\"ord-1002\",\"duration_ms\":4120,\"message\":\"Payment gateway timeout after 3 retries\"}" \
  "timestamp=$((now_ms - 30000)),message={\"timestamp\":\"2026-12-06T21:41:31Z\",\"level\":\"INFO\",\"service\":\"orders-processor\",\"orderId\":\"ord-1003\",\"duration_ms\":38,\"message\":\"Order settled successfully\"}" >/dev/null 2>&1 || true

mklog "/ecs/checkout-api" "ecs/checkout/9f8e7d6c" "14"
aws logs put-log-events --log-group-name "/ecs/checkout-api" --log-stream-name "ecs/checkout/9f8e7d6c" --log-events \
  "timestamp=$((now_ms - 100000)),message=ts=2026-12-06T21:40:10Z level=info svc=checkout method=POST status=200 duration_ms=54 msg=\"checkout completed\"" \
  "timestamp=$((now_ms - 70000)),message=ts=2026-12-06T21:40:40Z level=warn svc=checkout method=POST status=429 duration_ms=12 msg=\"rate limit near threshold\"" \
  "timestamp=$((now_ms - 40000)),message=ts=2026-12-06T21:41:10Z level=error svc=checkout method=POST status=502 duration_ms=3005 msg=\"upstream inventory unavailable\"" >/dev/null 2>&1 || true

mklog "/ec2/nginx-access" "web-prod-01" "7"
aws logs put-log-events --log-group-name "/ec2/nginx-access" --log-stream-name "web-prod-01" --log-events \
  "timestamp=$((now_ms - 80000)),message=2026-12-06T21:40:20Z INFO [nginx] GET /api/v1/orders 200 18ms" \
  "timestamp=$((now_ms - 50000)),message=2026-12-06T21:40:50Z WARN [nginx] Slow upstream response on /api/v1/checkout (1.42s)" \
  "timestamp=$((now_ms - 20000)),message=2026-12-06T21:41:20Z ERROR [nginx] 502 Bad Gateway connecting to 10.0.1.42:8080" >/dev/null 2>&1 || true

mklog "/app/billing-worker" "worker-01" "30"
aws logs put-log-events --log-group-name "/app/billing-worker" --log-stream-name "worker-01" --log-events \
  "timestamp=$((now_ms - 95000)),message=2026-12-07 15:01:02|INFO|billing|Invoice inv-401 settled for GBP 42.00" \
  "timestamp=$((now_ms - 65000)),message=2026-12-07 15:01:32|WARN|billing|Retry webhook delivery for inv-402" \
  "timestamp=$((now_ms - 35000)),message=2026-12-07 15:02:02|ERROR|billing|Stripe payout timeout on inv-403" >/dev/null 2>&1 || true

aws cloudwatch put-metric-alarm \
  --alarm-name "web-prod-01-high-cpu" \
  --alarm-description "CPU above 70% on web-prod-01" \
  --namespace "AWS/EC2" \
  --metric-name "CPUUtilization" \
  --dimensions "Name=InstanceId,Value=$web_id" \
  --statistic Average \
  --period 60 \
  --evaluation-periods 2 \
  --threshold 70 \
  --comparison-operator GreaterThanThreshold >/dev/null 2>&1 || true

aws cloudwatch set-alarm-state \
  --alarm-name "web-prod-01-high-cpu" \
  --state-value ALARM \
  --state-reason "Threshold Crossed: 1 datapoint [72.0] was greater than the threshold (70.0)." >/dev/null 2>&1 || true

aws cloudwatch put-metric-alarm \
  --alarm-name "orders-dlq-depth" \
  --alarm-description "Messages accumulating in orders-events-dev-dlq" \
  --namespace "AWS/SQS" \
  --metric-name "ApproximateNumberOfMessagesVisible" \
  --dimensions "Name=QueueName,Value=orders-events-dev-dlq" \
  --statistic Maximum \
  --period 60 \
  --evaluation-periods 1 \
  --threshold 5 \
  --comparison-operator GreaterThanThreshold >/dev/null 2>&1 || true

aws cloudwatch set-alarm-state \
  --alarm-name "orders-dlq-depth" \
  --state-value OK \
  --state-reason "Threshold OK: latest value 1.0 <= 5.0." >/dev/null 2>&1 || true

echo "Seeded Floci CloudWatch Log Groups:"
aws logs describe-log-groups --query 'logGroups[].logGroupName' --output table
echo "Seeded Floci CloudWatch Alarms:"
aws cloudwatch describe-alarms --query 'MetricAlarms[].[AlarmName,StateValue,MetricName]' --output table
