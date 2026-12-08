#!/usr/bin/env bash
# Starts two vLLM containers (Llama + Qwen) on an isolated Docker network - no host port
# is published at all, so nothing outside this box (and no other container except
# LiteLLM, which joins the same network in script 03) can reach them.
#
# Override defaults by exporting LLAMA_MODEL / QWEN_MODEL before running this script.
# Defaults are small/open models chosen to run safely without knowing exact memory yet -
# re-run with bigger models once 00-discover.sh's output is confirmed.
set -euo pipefail

LLAMA_MODEL="${LLAMA_MODEL:-meta-llama/Llama-3.1-8B-Instruct}"
QWEN_MODEL="${QWEN_MODEL:-Qwen/Qwen2.5-7B-Instruct}"

echo "Llama model: $LLAMA_MODEL  (gated - needs HF license acceptance + HUGGING_FACE_HUB_TOKEN)"
echo "Qwen model:  $QWEN_MODEL  (open, no token needed)"
echo

if [ -z "${HUGGING_FACE_HUB_TOKEN:-}" ]; then
  echo "WARNING: HUGGING_FACE_HUB_TOKEN is not set. Llama models are gated on Hugging Face -"
  echo "accept the license at huggingface.co/$LLAMA_MODEL, create a token at"
  echo "huggingface.co/settings/tokens, then: export HUGGING_FACE_HUB_TOKEN=hf_xxx"
  echo "Continuing anyway - the Llama container will fail to pull weights until this is set."
fi

if [ -n "${NGC_API_KEY:-}" ]; then
  docker login nvcr.io -u '$oauthtoken' --password-stdin <<<"$NGC_API_KEY"
else
  echo "NOTE: if the image pull below fails with 'unauthorized', you need an NGC login:"
  echo "  1. Create a free account at ngc.nvidia.com, generate an API key"
  echo "  2. docker login nvcr.io -u '\$oauthtoken' -p <your-ngc-api-key>"
fi

docker network create spark-net 2>/dev/null || true

docker run -d --name vllm-llama \
  --network spark-net \
  --gpus all --restart unless-stopped \
  -e HUGGING_FACE_HUB_TOKEN="${HUGGING_FACE_HUB_TOKEN:-}" \
  -v "$HOME/.cache/huggingface:/root/.cache/huggingface" \
  nvcr.io/nvidia/vllm:latest \
  --model "$LLAMA_MODEL" --served-model-name llama \
  --host 0.0.0.0 --port 8000

docker run -d --name vllm-qwen \
  --network spark-net \
  --gpus all --restart unless-stopped \
  -v "$HOME/.cache/huggingface:/root/.cache/huggingface" \
  nvcr.io/nvidia/vllm:latest \
  --model "$QWEN_MODEL" --served-model-name qwen \
  --host 0.0.0.0 --port 8000

echo
echo "Started on the isolated 'spark-net' network (no host ports published)."
echo "First run downloads model weights (can take a while) - check with:"
echo "  docker logs -f vllm-llama"
echo "  docker logs -f vllm-qwen"
