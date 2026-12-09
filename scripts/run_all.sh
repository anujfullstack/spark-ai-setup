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

echo "### Step 2: start vLLM (Qwen4-35B-A3B; export RUN_LLAMA=1 beforehand to also run Llama) ###"
./02-run-vllm.sh

echo "### Step 3: start LiteLLM Proxy (the per-person API front door) ###"
./03-run-litellm.sh

if [ "${SKIP_TLS:-}" != "1" ]; then
  echo "### Step 4: TLS front door (set SKIP_TLS=1 to skip, not recommended) ###"
  ./04-setup-tls.sh
else
  echo "### Step 4 skipped (SKIP_TLS=1) - you're on bare HTTP:4000, not production-ready ###"
fi

if [ "${SKIP_GUI:-}" != "1" ]; then
  echo "### Step 5: Open WebUI - shared chat GUI (set SKIP_GUI=1 to skip) ###"
  ./07-setup-open-webui.sh
else
  echo "### Step 5 skipped (SKIP_GUI=1) - API-only, no shared chat GUI ###"
fi

echo
echo "### Done. Issue and verify your first API key: ###"
echo "  ./05-issue-key.sh <your-name> 50 90d"
echo "  ./06-smoke-test.sh <the-key-it-prints>"
echo "Then repeat 05-issue-key.sh once per colleague (5-7 people -> 5-7 keys, never one shared key)."
echo "Open WebUI (if step 5 ran): https://$(hostname):8444 - create accounts there too."
