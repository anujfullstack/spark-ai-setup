#!/usr/bin/env bash
# End-to-end test: exercises the exact path a colleague's client would -
# HTTPS -> Caddy (:8443) -> LiteLLM -> vLLM -> model.
# Run after 04-setup-tls.sh and 05-issue-key.sh. Also handy as a quick "is this
# API healthy" check any time, before handing a key to someone new.
#
# Tests "qwen" by default (the only model running by default). Pass a comma-separated
# list as the 3rd arg to test more, e.g.: ./06-smoke-test.sh <key> myhost qwen,llama
set -euo pipefail

API_KEY="${1:?Usage: $0 <api-key> [host] [models-comma-separated]}"
HOST="${2:-$(hostname)}"
MODELS="${3:-qwen}"
BASE="https://$HOST:8443/v1"

test_model() {
  local model="$1"
  echo "--- $model ---"
  local http_code
  http_code="$(curl -sk -o /tmp/smoke-test-"$model".json -w '%{http_code}' \
    -X POST "$BASE/chat/completions" \
    -H "Authorization: Bearer $API_KEY" \
    -H "Content-Type: application/json" \
    -d "{\"model\": \"$model\", \"messages\": [{\"role\": \"user\", \"content\": \"Reply with exactly one word: ok\"}], \"max_tokens\": 1000}")"
  echo "HTTP $http_code"
  cat /tmp/smoke-test-"$model".json
  echo
  if [ "$http_code" != "200" ]; then
    echo "FAILED: $model did not return 200" >&2
    return 1
  fi
}

echo "Testing $BASE (via -k: trusting Caddy's cert without verifying - fine for an"
echo "internal smoke test; a colleague's real client should trust the actual CA, see"
echo "README.md's certificate-trust note for distributing it)."
echo

FAILED=0
IFS=',' read -ra MODEL_ARR <<< "$MODELS"
for m in "${MODEL_ARR[@]}"; do
  test_model "$m" || FAILED=1
  echo
done

if [ "$FAILED" = 0 ]; then
  echo "All tested models responded over the full HTTPS path. Safe to hand out this key."
else
  echo "At least one model failed - check 'docker logs vllm-qwen' (or vllm-llama if" >&2
  echo "testing it) and 'docker compose -f ../litellm/docker-compose.yml logs litellm'." >&2
  exit 1
fi
