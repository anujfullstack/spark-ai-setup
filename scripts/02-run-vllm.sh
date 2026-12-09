#!/usr/bin/env bash
# Starts vLLM on an isolated Docker network - no host port is published at all, so
# nothing outside this box (and no other container except LiteLLM, which joins the same
# network in script 03) can reach it.
#
# Default: Qwen4-35B-A3B-FP8 ONLY - the one model this box is built for. Qwen's own
# pre-quantized FP8 checkpoint (~57GB on disk; model card: "Model size 57B params" =
# 35B core + 20B n-gram embedding + 2B MTP). Llama is opt-in via RUN_LLAMA=1.
#
# Image: vLLM's own Qwen4 build, vllm/vllm-openai:qwen4 - confirmed working on
# spark-893e, 09 Dec 2026. Why not NVIDIA's NGC image (nvcr.io/nvidia/vllm):
#   - every NGC tag from 26.04 to 26.11 needs a driver newer (595-620) than the
#     newest NVIDIA ships for DGX Spark (580.x), and
#   - even bypassing that check, NGC's vLLM (0.33) doesn't recognize Qwen4's
#     `qwen4_moe` architecture. Qwen4 needs vLLM >= 0.36.0 (unreleased as of this
#     writing), per vLLM's own recipe: https://recipes.vllm.ai/Qwen/Qwen4-35B-A3B
# Switch VLLM_IMAGE to the stable vllm/vllm-openai:v0.36.0 once it's released.
#
# Flags follow that recipe's DGX Spark notes: --kv-cache-dtype fp8 (the qwen4 image
# predates NVFP4 KV cache on SM121), --gpu-memory-utilization 0.75 (GPU and CPU share
# memory). Qwen4's vision encoder needs an R595+ driver; text chat works on 580.
#
# Network prerequisites (Cisco Umbrella on this network blocked each until IT
# allow-listed it): huggingface.co, *.hf.co, *.xethub.hf.co, Docker Hub.
set -euo pipefail

VLLM_IMAGE="${VLLM_IMAGE:-vllm/vllm-openai:qwen4}"
GPU_MEM_UTIL="${GPU_MEM_UTIL:-0.80}"
# Tuning knobs (change one at a time, then re-run 08-load-test.sh to compare):
#   MAX_MODEL_LEN   longest prompt+answer per request, in tokens ("auto" = model max)
#   MAX_NUM_SEQS    most requests generated at once (empty = vLLM default)
#   VLLM_EXTRA_ARGS anything else vLLM accepts, passed through as-is
MAX_MODEL_LEN="${MAX_MODEL_LEN:-1048576}"
MAX_NUM_SEQS="${MAX_NUM_SEQS:-32}"
VLLM_EXTRA_ARGS="${VLLM_EXTRA_ARGS:-}"
TUNING_ARGS=(--max-model-len "$MAX_MODEL_LEN")
[ -n "$MAX_NUM_SEQS" ] && TUNING_ARGS+=(--max-num-seqs "$MAX_NUM_SEQS")
# shellcheck disable=SC2206
[ -n "$VLLM_EXTRA_ARGS" ] && TUNING_ARGS+=($VLLM_EXTRA_ARGS)
RUN_LLAMA="${RUN_LLAMA:-0}"
LLAMA_MODEL="${LLAMA_MODEL:-meta-llama/Llama-3.1-8B-Instruct}"

# Ordered best-first; first one that exists on Hugging Face wins. Override entirely
# with QWEN_MODEL=<exact-repo-id>.
QWEN_CANDIDATES=(
  "Qwen/Qwen4-35B-A3B-FP8"
  "Qwen/Qwen4-35B-A3B"
)

resolve_model() {
  local m
  for m in "$@"; do
    if curl -fsS -o /dev/null "https://huggingface.co/api/models/$m" 2>/dev/null; then
      echo "$m"
      return 0
    fi
    echo "  -- not found (or not reachable) on Hugging Face: $m" >&2
  done
  return 1
}

if [ -n "${QWEN_MODEL:-}" ]; then
  echo "QWEN_MODEL override set - using it as-is: $QWEN_MODEL"
else
  echo "Checking Qwen4-35B-A3B against Hugging Face..."
  if ! QWEN_MODEL="$(resolve_model "${QWEN_CANDIDATES[@]}")"; then
    echo >&2
    echo "ERROR: none of these resolved on Hugging Face:" >&2
    printf '  %s\n' "${QWEN_CANDIDATES[@]}" >&2
    echo "If 'curl https://huggingface.co' fails or returns a block.opendns.com page, it's" >&2
    echo "the network (see README Troubleshooting). Otherwise find the current repo at" >&2
    echo "https://huggingface.co/models?search=qwen4-35b and re-run with QWEN_MODEL=<repo-id>." >&2
    exit 1
  fi
  echo "Resolved: $QWEN_MODEL"
fi

echo
echo "vLLM image:  $VLLM_IMAGE"
echo "Qwen model:  $QWEN_MODEL  (open, no token needed)"
echo "GPU memory:  ${GPU_MEM_UTIL} of unified memory"
echo "Tuning:      ${TUNING_ARGS[*]}"
echo
echo "First run downloads ~57GB of weights into \$HOME/.cache/huggingface - this can take"
echo "a while and the log may sit quiet. Check progress with:"
echo "  du -sh \$HOME/.cache/huggingface/hub/models--$(echo "$QWEN_MODEL" | sed 's#/#--#g')"
echo

docker network create spark-net 2>/dev/null || true

# Re-runnable: replace any previous container.
docker rm -f vllm-qwen 2>/dev/null || true

# vllm/vllm-openai's entrypoint is already `vllm serve`, so the model comes first.
# --ipc/--ulimit: NVIDIA's recommended flags for vLLM in containers.
# VLLM_ENGINE_READY_TIMEOUT_S: first start (download + warm-up) can exceed the default.
docker run -d --name vllm-qwen \
  --network spark-net \
  --gpus all --restart unless-stopped \
  --ipc=host --ulimit memlock=-1 --ulimit stack=67108864 \
  -v "$HOME/.cache/huggingface:/root/.cache/huggingface" \
  -e VLLM_ENGINE_READY_TIMEOUT_S=3600 \
  "$VLLM_IMAGE" \
  "$QWEN_MODEL" --served-model-name qwen \
  --host 0.0.0.0 --port 8000 \
  --trust-remote-code --enable-prefix-caching "${TUNING_ARGS[@]}" \
  --kv-cache-dtype fp8 --gpu-memory-utilization "$GPU_MEM_UTIL" \
  --enable-auto-tool-choice --tool-call-parser qwen4 --reasoning-parser qwen4

if [ "$RUN_LLAMA" = "1" ]; then
  if [ -z "${HUGGING_FACE_HUB_TOKEN:-}" ]; then
    echo "WARNING: HUGGING_FACE_HUB_TOKEN is not set. Llama is gated on Hugging Face -"
    echo "accept the license at huggingface.co/$LLAMA_MODEL, create a token at"
    echo "huggingface.co/settings/tokens, then: export HUGGING_FACE_HUB_TOKEN=hf_xxx"
  fi
  echo "NOTE: Qwen4 already reserves ${GPU_MEM_UTIL} of memory - lower GPU_MEM_UTIL for"
  echo "both before running two models, or the second one will fail to start."
  docker rm -f vllm-llama 2>/dev/null || true
  docker run -d --name vllm-llama \
    --network spark-net \
    --gpus all --restart unless-stopped \
    --ipc=host --ulimit memlock=-1 --ulimit stack=67108864 \
    -e HUGGING_FACE_HUB_TOKEN="${HUGGING_FACE_HUB_TOKEN:-}" \
    -v "$HOME/.cache/huggingface:/root/.cache/huggingface" \
    "$VLLM_IMAGE" \
    "$LLAMA_MODEL" --served-model-name llama \
    --host 0.0.0.0 --port 8000 --quantization fp8 --gpu-memory-utilization 0.15
fi

echo
echo "Started on the isolated 'spark-net' network (no host ports published)."
echo "Ready when the log shows 'Application startup complete':"
echo "  docker logs -f vllm-qwen"
[ "$RUN_LLAMA" = "1" ] && echo "  docker logs -f vllm-llama"
exit 0
