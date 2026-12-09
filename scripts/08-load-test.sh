#!/usr/bin/env bash
# Load test: simulated users sending questions at a fixed total rate through the full
# HTTPS path, then a report with charts (report.html) plus the raw numbers.
#
#   ./08-load-test.sh                 # 5 users, 150 requests/min, 5 minutes
#   ./08-load-test.sh 5 60 3          # users, requests/min, minutes
#   MAX_TOKENS=800 ./08-load-test.sh  # longer answers (default 400)
#
# Issues one temporary LiteLLM key per simulated user (alias loadtest-userN-<time>,
# $5 budget, expires in 1 day), so the run also shows per user in the LiteLLM admin
# UI (Usage / Logs). The keys are never written to the results folder.
#
# Real users WILL notice slower answers while this runs - run it when nobody needs
# the assistant.
set -euo pipefail

USERS="${1:-5}"
RPM="${2:-150}"
MINUTES="${3:-5}"
MAX_TOKENS="${MAX_TOKENS:-400}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
ENV_FILE="$REPO_DIR/litellm/.env"

if [ ! -f "$ENV_FILE" ]; then
  echo "litellm/.env not found - run 03-run-litellm.sh first." >&2
  exit 1
fi
MASTER_KEY="$(grep '^LITELLM_MASTER_KEY=' "$ENV_FILE" | cut -d= -f2-)"

STAMP="$(date +%Y%m%d-%H%M)"
OUT="$REPO_DIR/loadtest-results/$STAMP"
mkdir -p "$OUT"

KEYS_FILE="$(mktemp)"
chmod 600 "$KEYS_FILE"
trap 'rm -f "$KEYS_FILE"' EXIT

echo "Issuing $USERS temporary keys (expire in 1 day)..."
for i in $(seq 1 "$USERS"); do
  ALIAS="loadtest-user$i-$STAMP"
  RESPONSE="$(curl -sS -X POST "http://localhost:4000/key/generate" \
    -H "Authorization: Bearer $MASTER_KEY" -H "Content-Type: application/json" \
    -d "{\"models\": [\"qwen\"], \"key_alias\": \"$ALIAS\", \"duration\": \"1d\", \"max_budget\": 5}")"
  KEY="$(printf '%s' "$RESPONSE" | grep -o '"key":"[^"]*"' | head -1 | cut -d'"' -f4)"
  if [ -z "$KEY" ]; then
    echo "Could not issue a key - response: $RESPONSE" >&2
    exit 1
  fi
  echo "loadtest-user$i $KEY" >> "$KEYS_FILE"
done

echo
echo "Starting in 5 seconds - press Ctrl+C to cancel. Real users will notice slower answers."
sleep 5

python3 "$SCRIPT_DIR/load_test.py" --keys-file "$KEYS_FILE" \
  --rpm "$RPM" --minutes "$MINUTES" --max-tokens "$MAX_TOKENS" --out "$OUT"

echo
echo "Open the report in the Spark's browser:  xdg-open $OUT/report.html"
echo "Or copy it to your PC (run on the PC, in PowerShell):"
echo "  scp $(whoami)@<spark-ip>:$OUT/report.html ."
