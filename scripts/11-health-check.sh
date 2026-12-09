#!/usr/bin/env bash
# Health check for the whole stack, with alerts when something breaks and again when
# it recovers (never repeated every run while it stays broken).
#
#   ./11-health-check.sh              # check now, print the result
#   ./11-health-check.sh --install    # run automatically every 5 minutes (cron)
#   ./11-health-check.sh --uninstall  # stop the automatic checks
#   ./11-health-check.sh --test-alert # send a test alert
#
# Alerts go to a Microsoft Teams channel if ALERT_WEBHOOK_URL is set in litellm/.env
# (Teams channel -> ... -> Workflows -> "Post to a channel when a webhook request is
# received" -> copy the URL). Without it, alerts only go to the log file and syslog.
# Note: on a filtered network the webhook host may need to be allowed by IT.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
ENV_FILE="$REPO_DIR/litellm/.env"
LOG_DIR="$REPO_DIR/logs"
LOG="$LOG_DIR/health.log"
STATE="$LOG_DIR/health.state"
mkdir -p "$LOG_DIR"

WEBHOOK="$(grep '^ALERT_WEBHOOK_URL=' "$ENV_FILE" 2>/dev/null | cut -d= -f2- || true)"
HOST="$(hostname)"

send_alert() {  # $1 title, $2 text
  logger -t spark-ai-health "$1 - $2" 2>/dev/null || true
  [ -z "$WEBHOOK" ] && return 0
  local payload
  payload="$(python3 -c '
import json, sys
title, text = sys.argv[1], sys.argv[2]
print(json.dumps({"type": "message", "attachments": [{
  "contentType": "application/vnd.microsoft.card.adaptive", "contentUrl": None,
  "content": {"$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
    "type": "AdaptiveCard", "version": "1.4", "body": [
      {"type": "TextBlock", "text": title, "weight": "Bolder", "size": "Medium", "wrap": True},
      {"type": "TextBlock", "text": text, "wrap": True}]}}]}))' "$1" "$2")"
  curl -sS -m 20 -o /dev/null -w "%{http_code}" -X POST "$WEBHOOK" \
    -H "Content-Type: application/json" -d "$payload" | grep -q '^2' \
    || echo "$(date '+%F %T') WARN could not deliver alert to webhook" >> "$LOG"
}

case "${1:-}" in
  --install)
    LINE="*/5 * * * * $SCRIPT_DIR/11-health-check.sh >/dev/null 2>&1"
    ( crontab -l 2>/dev/null | grep -v '11-health-check.sh'; echo "$LINE" ) | crontab -
    echo "Installed: health check every 5 minutes. Log: $LOG"
    [ -z "$WEBHOOK" ] && echo "No ALERT_WEBHOOK_URL in litellm/.env yet - alerts go to the log and syslog only."
    exit 0;;
  --uninstall)
    crontab -l 2>/dev/null | grep -v '11-health-check.sh' | crontab -
    echo "Removed the automatic health check."; exit 0;;
  --test-alert)
    [ -z "$WEBHOOK" ] && { echo "Set ALERT_WEBHOOK_URL in litellm/.env first." >&2; exit 1; }
    send_alert "✅ Test alert from AI assistant ($HOST)" "If you can read this, alerts are working."
    echo "Test alert sent - check the Teams channel."; exit 0;;
esac

FAILS=()
check() {  # $1 name, rest: command that must succeed
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "  OK    $name"; else echo "  FAIL  $name"; FAILS+=("$name"); fi
}
running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = "true" ]; }
http_ok() { [ "$(curl -sk -m 15 -o /dev/null -w '%{http_code}' "$1")" = "200" ]; }
model_answers() {
  docker exec vllm-qwen python3 -c "
import json, urllib.request
r = urllib.request.Request('http://localhost:8000/v1/chat/completions',
    data=json.dumps({'model': 'qwen', 'messages': [{'role': 'user', 'content': 'ok'}], 'max_tokens': 5}).encode(),
    headers={'Content-Type': 'application/json'})
assert json.load(urllib.request.urlopen(r, timeout=60))['choices']"
}
disk_ok() { [ "$(df --output=pcent / | tail -1 | tr -dc '0-9')" -lt 90 ]; }

echo "Health check $(date '+%F %T') on $HOST"
check "AI engine running (vllm-qwen)"        running vllm-qwen
check "Gateway running (LiteLLM)"           running litellm-litellm-1
check "Database running (Postgres)"         running litellm-db-1
check "HTTPS front door running (Caddy)"    running litellm-caddy-1
check "Chat website running (Open WebUI)"   running litellm-open-webui-1
check "Model answers a question"            model_answers
check "Gateway healthy"                     http_ok http://localhost:4000/health/liveliness
check "API reachable over HTTPS (:8443)"    http_ok https://localhost:8443/health/liveliness
check "Chat website over HTTPS (:8444)"     http_ok https://localhost:8444/
check "Disk below 90% full"                 disk_ok

PREV="$(cat "$STATE" 2>/dev/null || echo OK)"
if [ ${#FAILS[@]} -eq 0 ]; then
  NOW="OK"
  echo "$(date '+%F %T') OK" >> "$LOG"
  echo "All checks passed."
else
  NOW="$(IFS='; '; echo "${FAILS[*]}")"
  echo "$(date '+%F %T') FAIL $NOW" >> "$LOG"
  echo "${#FAILS[@]} check(s) failed."
fi

if [ "$NOW" != "$PREV" ]; then
  if [ "$NOW" = "OK" ]; then
    send_alert "✅ AI assistant recovered ($HOST)" "All checks pass again at $(date '+%F %T'). Previously failing: $PREV"
  else
    send_alert "🔴 AI assistant problem ($HOST)" "Failing at $(date '+%F %T'): $NOW. Containers restart automatically; if this persists, see the runbook. Log: $LOG"
  fi
fi
echo "$NOW" > "$STATE"
[ "$NOW" = "OK" ]
