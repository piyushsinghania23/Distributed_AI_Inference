#!/usr/bin/env bash
set -euo pipefail

API_BASE_URL="${1:?Usage: ./scripts/smoke-test.sh http://<api-host>:8080}"

echo "POST ${API_BASE_URL}/v1/infer"
curl -sS -X POST "${API_BASE_URL}/v1/infer" \
  -H "Content-Type: application/json" \
  -d '{
    "prompt": "Write one short sentence about distributed systems:",
    "max_new_tokens": 24,
    "temperature": 0.8
  }' | tee /tmp/infer_response.json

echo
echo "GET ${API_BASE_URL}/v1/history?limit=3"
curl -sS "${API_BASE_URL}/v1/history?limit=3"
echo
