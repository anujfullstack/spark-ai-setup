#!/usr/bin/env bash
# Starts vLLM containers on an isolated Docker network - no host port is published at
# all, so nothing outside this box (and no other container except LiteLLM, which joins
# the same network in script 03) can reach them.
#
# Default: Qwen4-35B-A3B ONLY (per explicit decision - it's the one model this box is
# being built for, and 128GB is comfortably enough for it alone). Llama is opt-in - see
# RUN_LLAMA below - not started by default.
#
# Qwen4-35B-A3B is CONFIRMED (checked directly against the Hugging Face API, 08 Dec
# 2026): Qwen/Qwen4-35B-A3B is real, public, not gated - 33 BF16 shards, model card
# states "Model size 57B params" (the "35B" figure in press coverage is the core
# transformer only; the real on-disk total also includes a 20B n-gram embedding + 2B
# MTP component). Qwen/Qwen4-35B-A3B-FP8 - Qwen's OWN pre-quantized checkpoint - also
# exists and is preferred here: ~57-60GB on disk vs ~113GB for the full BF16 checkpoint,
# and it sidesteps trusting vLLM's generic on-the-fly FP8 quantization against this
# model's non-standard n-gram-embedding/MTP components (tagged `qwen4_moe`, a newer
# architecture vLLM's dynamic quantizer may not special-case correctly).
# Still resolved dynamically against the HF API rather than hardcoded outright, as a
# safety net in case Qwen renames/retags it later. Override entirely with
# QWEN_MODEL=<exact-repo-id> if needed.
set -euo pipefail

QUANT_FLAG_DEFAULT="--quantization fp8"
RUN_LLAMA="${RUN_LLAMA:-0}"
LLAMA_MODEL="${LLAMA_MODEL:-meta-llama/Llama-3.1-8B-Instruct}"

# NGC does not publish a `:latest` tag for nvcr.io/nvidia/vllm - confirmed 09 Dec 2026
# against the NGC catalog page (catalog.ngc.nvidia.com/orgs/nvidia/containers/vllm),
# which lists versioned tags only (<YY.MM>-py3, e.g. 26.11-py3). `docker run ...:latest`
# fails with "manifest unknown" because that tag doesn't exist, not because of a network
# block. Pin an explicit tag here; override with VLLM_IMAGE=nvcr.io/nvidia/vllm:<tag> if
# NGC has since moved past this one (check the Tags page at the URL above).
VLLM_IMAGE="${VLLM_IMAGE:-nvcr.io/nvidia/vllm:26.11-py3}"

# Ordered best-first; first one that exists on Hugging Face wins. The official
# pre-quantized FP8 checkpoint comes first (confirmed real, smaller, safer - see above).
# Qwen3.6 entries are a last-resort fallback only, in case Qwen4-35B-A3B is ever
# retagged - both Qwen4-35B-A3B and Qwen3.6-35B-A3B are confirmed to be separate, real,
# distinct Hugging Face repos as of this writing.
QWEN_CANDIDATES=(
  "Qwen/Qwen4-35B-A3B-FP8"
  "Qwen/Qwen4-35B-A3B"
  "Qwen/Qwen3.6-35B-A3B-FP8"
  "Qwen/Qwen3.6-35B-A3B"
)

resolve_model() {
  # $1 = candidate list (space-separated); prints the first that exists, exit 1 if none do.
  local m
  for m in $1; do
    if curl -fsS -o /dev/null "https://huggingface.co/api/models/$m" 2>/dev/null; then
      echo "$m"
      return 0
    fi
    echo "  -- not found on Hugging Face: $m" >&2
  done
  return 1
}

if [ -n "${QWEN_MODEL:-}" ]; then
  echo "QWEN_MODEL override set - using it as-is, skipping auto-detection: $QWEN_MODEL"
else
  echo "Checking Qwen4-35B-A3B-FP8 (and fallbacks) against Hugging Face..."
  if ! QWEN_MODEL="$(resolve_model "${QWEN_CANDIDATES[*]}")"; then
    echo >&2
    echo "ERROR: none of these resolved on Hugging Face (confirmed working as of 08 Dec" >&2
    echo "2026 - if this fails now, something changed upstream):" >&2
    printf '  %s\n' "${QWEN_CANDIDATES[@]}" >&2
    echo "Find the current one at https://huggingface.co/models?search=qwen4-35b" >&2
    echo "then re-run with:  QWEN_MODEL=<exact-repo-id> ./02-run-vllm.sh" >&2
    exit 1
  fi
  echo "Resolved: $QWEN_MODEL"
fi

# A pre-quantized checkpoint (repo id ending -FP8/-fp4) already has quantized weights -
# don't also pass --quantization, vLLM would try to quantize an already-quantized model.
case "$QWEN_MODEL" in
  *-FP8|*-fp8|*-FP4|*-fp4) QUANT_FLAG="" ;;
  *) QUANT_FLAG="$QUANT_FLAG_DEFAULT" ;;
esac

echo
echo "vLLM image:  $VLLM_IMAGE"
echo "Qwen model:  $QWEN_MODEL  (open, no token needed)  quant: ${QUANT_FLAG:-none, already quantized}"
if [ "$RUN_LLAMA" = "1" ]; then
  echo "Llama model: $LLAMA_MODEL  (gated - needs HF license acceptance + HUGGING_FACE_HUB_TOKEN)"
else
  echo "Llama: not starting (RUN_LLAMA=1 ./02-run-vllm.sh to also run $LLAMA_MODEL)"
fi
echo
echo "Size: Qwen4-35B-A3B is ~57GB on disk at FP8 (confirmed against its Hugging Face"
echo "model card - 'Model size 57B params', mostly FP8 + a small BF16 remainder)."
echo "Leaves ~68-70GB of this box's 128GB for KV cache/OS running alone. Verify after"
echo "download: du -sh \$HOME/.cache/huggingface/hub/models--\$(echo \"$QWEN_MODEL\" | tr '/' '-')"
echo

if [ -n "${NGC_API_KEY:-}" ]; then
  docker login nvcr.io -u '$oauthtoken' --password-stdin <<<"$NGC_API_KEY"
else
  echo "NOTE: if the image pull below fails with 'unauthorized', you need an NGC login:"
  echo "  1. Create a free account at ngc.nvidia.com, generate an API key"
  echo "  2. docker login nvcr.io -u '\$oauthtoken' -p <your-ngc-api-key>"
fi

docker network create spark-net 2>/dev/null || true

# Fail fast if this image needs a newer driver than the host has - otherwise the
# container just crash-loops under --restart with a "compatibility mode is UNAVAILABLE"
# error buried in docker logs. NGC images record their minimum in CUDA_DRIVER_VERSION.
HOST_DRIVER="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -n1)"
docker pull "$VLLM_IMAGE"
NEED_DRIVER="$(docker image inspect "$VLLM_IMAGE" --format '{{range .Config.Env}}{{println .}}{{end}}' \
  | sed -n 's/^CUDA_DRIVER_VERSION=//p' | head -n1)"
if [ -n "$NEED_DRIVER" ] && [ "$(printf '%s\n%s\n' "$NEED_DRIVER" "$HOST_DRIVER" | sort -V | head -n1)" != "$NEED_DRIVER" ]; then
  echo "ERROR: $VLLM_IMAGE needs NVIDIA driver >= $NEED_DRIVER, host has $HOST_DRIVER." >&2
  echo "Pick an older tag (see scripts/README.md 'Picking a vLLM image tag'), then:" >&2
  echo "  VLLM_IMAGE=nvcr.io/nvidia/vllm:<tag> ./02-run-vllm.sh" >&2
  exit 1
fi

# Re-runnable: replace any previous (possibly crash-looping) container.
docker rm -f vllm-qwen 2>/dev/null || true

# NGC's image has no API-server entrypoint, so the command must start with `vllm serve`
# (bare --model flags only work with the community vllm/vllm-openai image).
# --ipc/--ulimit are NVIDIA's own recommended flags (printed by the container at startup).
# GPU_MEM_UTIL < vLLM's 0.9 default: Spark's memory is shared with the OS and the other
# containers, and NVIDIA's release notes list OOM on unified-memory systems as a known issue.
docker run -d --name vllm-qwen \
  --network spark-net \
  --gpus all --restart unless-stopped \
  --ipc=host --ulimit memlock=-1 --ulimit stack=67108864 \
  -v "$HOME/.cache/huggingface:/root/.cache/huggingface" \
  "$VLLM_IMAGE" \
  vllm serve "$QWEN_MODEL" --served-model-name qwen \
  --host 0.0.0.0 --port 8000 \
  --gpu-memory-utilization "${GPU_MEM_UTIL:-0.80}" $QUANT_FLAG

if [ "$RUN_LLAMA" = "1" ]; then
  if [ -z "${HUGGING_FACE_HUB_TOKEN:-}" ]; then
    echo "WARNING: HUGGING_FACE_HUB_TOKEN is not set. Llama is gated on Hugging Face -"
    echo "accept the license at huggingface.co/$LLAMA_MODEL, create a token at"
    echo "huggingface.co/settings/tokens, then: export HUGGING_FACE_HUB_TOKEN=hf_xxx"
    echo "Continuing anyway - the Llama container will fail to pull weights until this is set."
  fi
  docker rm -f vllm-llama 2>/dev/null || true
  docker run -d --name vllm-llama \
    --network spark-net \
    --gpus all --restart unless-stopped \
    --ipc=host --ulimit memlock=-1 --ulimit stack=67108864 \
    -e HUGGING_FACE_HUB_TOKEN="${HUGGING_FACE_HUB_TOKEN:-}" \
    -v "$HOME/.cache/huggingface:/root/.cache/huggingface" \
    "$VLLM_IMAGE" \
    vllm serve "$LLAMA_MODEL" --served-model-name llama \
    --host 0.0.0.0 --port 8000 $QUANT_FLAG_DEFAULT
fi

echo
echo "Started on the isolated 'spark-net' network (no host ports published)."
echo "First run downloads model weights (tens of GB, can take a while) - watch with:"
echo "  docker logs -f vllm-qwen"
[ "$RUN_LLAMA" = "1" ] && echo "  docker logs -f vllm-llama"
exit 0
