#!/usr/bin/env bash
# Downloads LiteLLM's official Docker Compose stack (proxy + Postgres), joins it to the
# same 'spark-net' network the vLLM containers are on (script 02), and starts it.
# Safe to re-run - it won't regenerate keys if litellm/.env already exists.
set -euo pipefail

cd "$(dirname "$0")/../litellm"

docker network create spark-net 2>/dev/null || true

if [ ! -f docker-compose.yml ]; then
  curl -sSLO https://github.com/BerriAI/litellm/raw/main/litellm/deploy/compose/docker-compose.yml
fi

if [ ! -f .env ]; then
  printf 'LITELLM_MASTER_KEY=sk-%s\nLITELLM_SALT_KEY=sk-%s\n' \
    "$(openssl rand -hex 32)" "$(openssl rand -hex 32)" > .env
  echo "Generated litellm/.env - BACK THIS FILE UP. If the salt key is ever lost or"
  echo "regenerated, every previously-issued key becomes unreadable."
fi

# Only the gateway (its Postgres comes up via depends_on). Caddy and Open WebUI are
# started by 04 and 07 - starting them here would bring Open WebUI up before its
# LiteLLM service key exists.
LITELLM_ENV_FILE=.env docker compose up -d litellm

echo "Waiting for LiteLLM to report healthy (first start runs DB migrations)..."
for _ in $(seq 1 60); do
  if curl -fsS -o /dev/null http://localhost:4000/health/liveliness 2>/dev/null; then
    echo "LiteLLM is up."
    break
  fi
  sleep 5
done
curl -fsS -o /dev/null http://localhost:4000/health/liveliness 2>/dev/null || {
  echo "LiteLLM did not come up within 5 minutes - check: docker compose logs litellm" >&2
  exit 1
}

echo
echo "LiteLLM Proxy starting on http://$(hostname):4000"
echo "Admin UI: http://$(hostname):4000/ui  (log in with LITELLM_MASTER_KEY from litellm/.env)"
echo
echo "If 'docker compose' complains the 'litellm' service doesn't exist, open"
echo "litellm/docker-compose.yml, check the actual service name, and fix it in"
echo "litellm/docker-compose.override.yml to match."
