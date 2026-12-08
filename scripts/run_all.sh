#!/usr/bin/env bash
# Runs the whole setup in order. Re-run safely - each step is idempotent where possible.
# Read SPARK_LLM_SETUP.md section 8 before running this the first time.
set -euo pipefail
cd "$(dirname "$0")"

echo "### Step 0: discover hardware/OS ###"
./00-discover.sh
echo
read -p "Looks right? Press Enter to continue, or Ctrl+C to stop and investigate. "

echo "### Step 1: install Docker + NVIDIA Container Toolkit (skips if already present) ###"
./01-install-prereqs.sh

echo "### Step 2: start vLLM (Llama + Qwen) ###"
./02-run-vllm.sh

echo "### Step 3: start LiteLLM Proxy (the per-person API front door) ###"
./03-run-litellm.sh

echo
echo "### Done. Issue your first API key with: ###"
echo "  cd ../litellm && docker compose exec litellm litellm-proxy keys generate --models llama,qwen --key-alias <name>"
echo "(exact CLI invocation may differ slightly by LiteLLM version - check --help if this errors)"
