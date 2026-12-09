#!/usr/bin/env bash
# Issues one per-person LiteLLM virtual API key. Run once per colleague - never hand
# out the master key or a shared key. Run this ON the Spark box (uses localhost:4000
# directly, bypassing the TLS front door - fine for an admin-only action).
#
# Uses LiteLLM's documented REST endpoint (POST /key/generate) rather than a CLI
# subcommand, since the exact CLI name has moved between LiteLLM versions - the HTTP
# API is the stable contract.
set -euo pipefail

ALIAS="${1:?Usage: $0 <key-alias> [monthly-budget] [duration] [models]}"
# Budget is in LiteLLM's internal credits (priced in config.yaml), reset every
# BUDGET_PERIOD. 10 credits = ~12M output tokens - far above normal use; it exists to
# catch runaway scripts, not to ration people.
BUDGET="${2:-10}"
DURATION="${3:-90d}"
MODELS="${4:-qwen,qwen-fast-100k,qwen-deep-100k,qwen-fast-1m,qwen-deep-1m}"
BUDGET_PERIOD="${BUDGET_PERIOD:-30d}"
# Fairness limits per key: requests per minute, and requests running at the same time.
RPM_LIMIT="${RPM_LIMIT:-10}"
MAX_PARALLEL="${MAX_PARALLEL:-2}"

cd "$(dirname "$0")/../litellm"

if [ ! -f .env ]; then
  echo "litellm/.env not found - run 03-run-litellm.sh first." >&2
  exit 1
fi
MASTER_KEY="$(grep '^LITELLM_MASTER_KEY=' .env | cut -d= -f2-)"

MODELS_JSON="$(printf '%s' "$MODELS" | sed -E 's/([^,]+)/"\1"/g; s/,/, /g')"

RESPONSE="$(curl -sS -X POST "http://localhost:4000/key/generate" \
  -H "Authorization: Bearer $MASTER_KEY" \
  -H "Content-Type: application/json" \
  -d "{\"models\": [$MODELS_JSON], \"key_alias\": \"$ALIAS\", \"duration\": \"$DURATION\", \"max_budget\": $BUDGET, \"budget_duration\": \"$BUDGET_PERIOD\", \"rpm_limit\": $RPM_LIMIT, \"max_parallel_requests\": $MAX_PARALLEL}")"

KEY="$(printf '%s' "$RESPONSE" | grep -o '"key":"[^"]*"' | head -1 | cut -d'"' -f4)"

if [ -z "$KEY" ]; then
  echo "Did not get a key back - full response below, check it for the error:" >&2
  echo "$RESPONSE" >&2
  exit 1
fi

echo "Issued key for '$ALIAS'  (models: $MODELS, expires in: $DURATION)"
echo "Limits: $RPM_LIMIT requests/min, $MAX_PARALLEL at a time, $BUDGET credits per $BUDGET_PERIOD"
echo
echo "Send '$ALIAS' this (the key is shown once - it's not retrievable again, only revocable):"
echo "----------------------------------------------------------------------"
echo "Base URL: https://$(hostname):8443/v1"
echo "API key:  $KEY"
echo "----------------------------------------------------------------------"
echo
echo "Verify it works before sending it on: ./06-smoke-test.sh $KEY"
