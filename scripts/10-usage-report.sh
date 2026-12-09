#!/usr/bin/env bash
# Usage report from LiteLLM's own request log (its Postgres database): totals, per
# key/person, per day, and busiest hours. Prints to the terminal and saves CSV files
# for Excel.
#
#   ./10-usage-report.sh          # last 30 days
#   ./10-usage-report.sh 7        # last 7 days
#
# "Person" is the Open WebUI user LiteLLM recorded for chat traffic (forwarded headers,
# see config.yaml), or the key name for API keys. Load-test keys are excluded.
# Credits use the internal price in config.yaml.
set -euo pipefail

DAYS="${1:-30}"
case "$DAYS" in ''|*[!0-9]*) echo "Usage: $0 [days]" >&2; exit 1;; esac

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR/../litellm"
OUT="$SCRIPT_DIR/../usage-reports/$(date +%Y-%m-%d)-last-${DAYS}d"
mkdir -p "$OUT"

psql_q() { docker compose exec -T db psql -U llmproxy -d litellm -v ON_ERROR_STOP=1 "$@"; }

# One filtered view of the log, reused by every query below.
BASE="WITH l AS (
  SELECT \"startTime\" AS t,
         EXTRACT(EPOCH FROM (\"endTime\" - \"startTime\")) AS secs,
         COALESCE(prompt_tokens,0) AS pin, COALESCE(completion_tokens,0) AS pout,
         COALESCE(spend,0) AS spend,
         COALESCE(metadata->>'user_api_key_alias', LEFT(api_key, 10)) AS key_name,
         COALESCE(NULLIF(end_user,''), NULLIF(\"user\",''),
                  metadata->>'user_api_key_alias', LEFT(api_key, 10)) AS person
  FROM \"LiteLLM_SpendLogs\"
  WHERE \"startTime\" >= NOW() - INTERVAL '$DAYS days'
    AND COALESCE(metadata->>'user_api_key_alias','') NOT LIKE 'loadtest-%'
)"

declare -A Q
Q[1_summary]="$BASE SELECT COUNT(*) AS requests, COUNT(DISTINCT person) AS people,
  SUM(pin) AS input_tokens, SUM(pout) AS output_tokens, ROUND(SUM(spend)::numeric, 4) AS credits,
  ROUND(AVG(secs)::numeric, 1) AS avg_seconds,
  ROUND((PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY secs))::numeric, 1) AS p95_seconds FROM l"
Q[2_per_person]="$BASE SELECT person, key_name, COUNT(*) AS requests, SUM(pout) AS output_tokens,
  ROUND(SUM(spend)::numeric, 4) AS credits, ROUND(AVG(secs)::numeric, 1) AS avg_seconds,
  MAX(t)::date AS last_used FROM l GROUP BY person, key_name ORDER BY requests DESC"
Q[3_per_day]="$BASE SELECT t::date AS day, COUNT(*) AS requests, COUNT(DISTINCT person) AS people,
  SUM(pout) AS output_tokens, ROUND(AVG(secs)::numeric, 1) AS avg_seconds FROM l GROUP BY 1 ORDER BY 1"
Q[4_busiest_hours]="$BASE SELECT EXTRACT(HOUR FROM t)::int AS hour_utc, COUNT(*) AS requests
  FROM l GROUP BY 1 ORDER BY 1"

TITLES=([1]="Summary" [2]="Per person / key" [3]="Per day" [4]="By hour of day (UTC)")

echo "AI assistant usage - last $DAYS days (generated $(date '+%Y-%m-%d %H:%M'))"
for name in 1_summary 2_per_person 3_per_day 4_busiest_hours; do
  echo
  echo "== ${TITLES[${name%%_*}]} =="
  if ! psql_q -P footer=off -c "${Q[$name]}"; then
    echo "Query failed - LiteLLM's table layout may differ in this version." >&2
    exit 1
  fi
  psql_q -c "COPY (${Q[$name]}) TO STDOUT WITH CSV HEADER" > "$OUT/$name.csv"
done

echo
echo "CSV files (open in Excel): $OUT"
echo "Charts: LiteLLM admin page -> Usage."
