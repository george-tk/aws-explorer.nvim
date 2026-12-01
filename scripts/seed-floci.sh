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
mkbucket "empty-sandbox"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat >"$tmp/config.json" <<'EOF'
{
  "env": "local-floci",
  "feature_flags": {
    "s3_explorer": true,
    "live_edit": true
  },
  "max_page_size": 100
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

aws s3 cp "$tmp/config.json" s3://app-assets/config/app.json --quiet
aws s3 cp "$tmp/README.md" s3://app-assets/README.md --quiet
aws s3 cp "$tmp/users.csv" s3://app-assets/exports/users.csv --quiet
aws s3 cp "$tmp/2026-12-01.log" s3://analytics-logs/logs/2026/12/2026-12-01.log --quiet

echo "Seeded Floci buckets:"
aws s3 ls
