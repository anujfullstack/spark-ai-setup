#!/usr/bin/env bash
# Starts Open WebUI - the shared chat GUI the 5-7 colleagues log into, instead of
# LM Studio (LM Studio's chat UI can't point at a remote backend without an unofficial
# third-party plugin - not something to put in a production path). Open WebUI is
# LiteLLM's own documented pattern for exactly this: one shared backend, a proper
# multi-user web GUI in front of it.
#
# Each person still gets their own Open WebUI login (their own chat history), but the
# LiteLLM-side spend tracking for GUI traffic is pooled under one shared service key
# (see the comment on the open-webui service in docker-compose.override.yml for why,
# and README.md for the documented upgrade path to per-person attribution via SSO).
set -euo pipefail

cd "$(dirname "$0")/../litellm"

if [ ! -f .env ]; then
  echo "litellm/.env not found - run 03-run-litellm.sh first." >&2
  exit 1
fi

# One key shared by every chat user, so its limits protect the server as a whole:
# 50 requests/min and 10 at a time across all GUI users, 50 credits per 30 days.
# Apply the same to an existing key with ./09-apply-limits.sh.
GUI_KEY_LIMITS='{"models": ["qwen", "qwen-fast-100k", "qwen-deep-100k", "qwen-fast-1m", "qwen-deep-1m"], "key_alias": "open-webui-gui", "duration": "365d", "max_budget": 50, "budget_duration": "30d", "rpm_limit": 50, "max_parallel_requests": 10}'

if ! grep -q '^OPEN_WEBUI_LITELLM_KEY=' .env 2>/dev/null; then
  echo "Issuing a LiteLLM service key for Open WebUI's backend connection..."
  MASTER_KEY="$(grep '^LITELLM_MASTER_KEY=' .env | cut -d= -f2-)"
  RESPONSE="$(curl -sS -X POST "http://localhost:4000/key/generate" \
    -H "Authorization: Bearer $MASTER_KEY" \
    -H "Content-Type: application/json" \
    -d "$GUI_KEY_LIMITS")"
  KEY="$(printf '%s' "$RESPONSE" | grep -o '"key":"[^"]*"' | head -1 | cut -d'"' -f4)"
  if [ -z "$KEY" ]; then
    echo "Did not get a key back - full response below:" >&2
    echo "$RESPONSE" >&2
    exit 1
  fi
  echo "OPEN_WEBUI_LITELLM_KEY=$KEY" >> .env
  echo "Saved it to litellm/.env as OPEN_WEBUI_LITELLM_KEY (limits pooled across all GUI users)."
else
  echo "OPEN_WEBUI_LITELLM_KEY already set in litellm/.env - reusing it."
fi

docker network create spark-net 2>/dev/null || true
docker compose up -d open-webui caddy

echo
echo "Open WebUI starting: https://$(hostname):8444"
echo "First account anyone creates there becomes its admin - make that you, then create"
echo "one account per colleague (Settings -> Admin Panel -> Users -> Add User), or leave"
echo "self-signup on short-term if that's faster for a first rollout."
echo
echo "Trust Caddy's certificate first if this is a fresh box - see README.md's"
echo "certificate-trust note (same root CA as the :8443 API endpoint)."
