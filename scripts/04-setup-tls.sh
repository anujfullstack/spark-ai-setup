#!/usr/bin/env bash
# Puts Caddy in front of LiteLLM for real TLS - closes the "bare HTTP, even if
# VPN-only, isn't professional" gap from SPARK_LLM_SETUP.md §5/§6. Safe to re-run.
set -euo pipefail

cd "$(dirname "$0")/../litellm"

docker network create spark-net 2>/dev/null || true

# --no-deps: don't let Caddy's depends_on start Open WebUI here. Open WebUI saves its
# connection settings (including the LiteLLM key) to its database on first start and
# ignores env changes after that - if it starts before 07 has issued its key, it keeps
# a blank key. Caddy just returns 502 on :8444 until 07 brings Open WebUI up.
docker compose up -d --no-deps caddy

echo
echo "TLS front door up: https://$(hostname):8443"
echo "Point colleagues at :8443, not :4000 - once this is confirmed working, firewall"
echo "4000 off entirely (even on the internal subnet) so there's no bare-HTTP path left."
echo
echo "First connection from a new client: Caddy's self-signed root CA isn't trusted yet."
echo "Either distribute it:"
echo "  docker compose exec caddy cat /data/caddy/pki/authorities/local/root.crt"
echo "or replace it with Rexel's own internal CA - drop cert.pem/key.pem under"
echo "litellm/certs/ and edit litellm/Caddyfile per the comment in that file."
