#!/usr/bin/env bash
# Applies usage limits to a running install: reloads LiteLLM so the internal token
# price in config.yaml takes effect, then puts limits on the shared Open WebUI key
# (all chat users together). New per-person API keys get their own limits from
# 05-issue-key.sh. Safe to re-run.
#
# Change any value with an environment variable, e.g.:
#   GUI_RPM=200 GUI_PARALLEL=16 ./09-apply-limits.sh
set -euo pipefail

GUI_RPM="${GUI_RPM:-50}"           # requests per minute, all chat users together
GUI_PARALLEL="${GUI_PARALLEL:-10}"  # answers being generated at the same time
GUI_BUDGET="${GUI_BUDGET:-50}"      # credits per period (see config.yaml pricing)
GUI_PERIOD="${GUI_PERIOD:-30d}"

cd "$(dirname "$0")/../litellm"
[ -f .env ] || { echo "litellm/.env not found - run 03-run-litellm.sh first." >&2; exit 1; }
MASTER_KEY="$(grep '^LITELLM_MASTER_KEY=' .env | cut -d= -f2-)"
GUI_KEY="$(grep '^OPEN_WEBUI_LITELLM_KEY=' .env | cut -d= -f2- || true)"

echo "Reloading LiteLLM so the token price in config.yaml takes effect..."
docker compose up -d --force-recreate litellm >/dev/null
for _ in $(seq 1 60); do
  curl -fsS -o /dev/null http://localhost:4000/health/liveliness 2>/dev/null && break
  sleep 5
done
curl -fsS -o /dev/null http://localhost:4000/health/liveliness || {
  echo "LiteLLM did not come back - check: docker compose logs litellm" >&2; exit 1; }
echo "LiteLLM is up."

if [ -z "$GUI_KEY" ]; then
  echo "No OPEN_WEBUI_LITELLM_KEY in .env - skipping the chat key (07 sets it with limits)."
  exit 0
fi

RESPONSE="$(curl -sS -X POST http://localhost:4000/key/update \
  -H "Authorization: Bearer $MASTER_KEY" -H "Content-Type: application/json" \
  -d "{\"key\": \"$GUI_KEY\", \"models\": [\"qwen\", \"qwen-fast-100k\", \"qwen-deep-100k\", \"qwen-fast-1m\", \"qwen-deep-1m\"], \"rpm_limit\": $GUI_RPM, \"max_parallel_requests\": $GUI_PARALLEL, \"max_budget\": $GUI_BUDGET, \"budget_duration\": \"$GUI_PERIOD\"}")"
if [ -n "$RESPONSE" ] && ! printf '%s' "$RESPONSE" | grep -qi '"error"'; then
  echo "Chat (Open WebUI) key limits: $GUI_RPM requests/min, $GUI_PARALLEL at a time, $GUI_BUDGET credits per $GUI_PERIOD."
else
  echo "Key update did not confirm - response:" >&2
  echo "$RESPONSE" >&2
  exit 1
fi
echo
echo "See and change limits per key in the admin page: https://<spark>:8443/ui -> Virtual Keys."
