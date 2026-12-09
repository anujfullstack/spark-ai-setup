# Running this on the Spark box

```bash
git clone https://github.com/anujfullstack/spark-ai-setup.git
cd spark-ai-setup/scripts
chmod +x *.sh          # git preserves the executable bit, but chmod again if it was lost in transit
./run_all.sh
```

That runs, in order: hardware discovery (00) → Docker/NVIDIA toolkit install (01) → vLLM
with Qwen4-35B-A3B (02, auto-detected - see its header comment; `RUN_LLAMA=1` adds Llama
too, off by default) → LiteLLM Proxy, the per-person API gateway (03) → Caddy TLS on
:8443 (04) → Open WebUI, the shared chat GUI, on :8444 (07; `SKIP_GUI=1` to skip). It
pauses once after discovery so you can sanity-check the hardware output before anything
installs.

After that, issue and verify API keys (one per colleague, never shared):
```bash
./05-issue-key.sh <their-name> 50 90d    # prints a key scoped to qwen
./06-smoke-test.sh <the-key-it-printed>  # confirms it actually works end-to-end
```

And create each colleague an Open WebUI account at `https://<spark-hostname>:8444`
(Settings → Admin Panel → Users → Add User) if they'd rather chat than call the API.

Read `../README.md` for the full install/usage guide, and `../SPARK_LLM_SETUP.md` section
8 for *why* the pieces fit together this way (including the evidence behind each
decision - Qwen4's real repo/size, LM Studio vs Open WebUI, LiteLLM's documented
features), not just the commands.

## Picking a vLLM image tag

NGC publishes versioned tags only (no `:latest`), and newer tags need newer NVIDIA
drivers - `26.11-py3` needs driver 620.70+, and spark-893e shipped with 580.178.04.
NVIDIA's release notes list CUDA versions per tag but not driver minimums, so check
each tag's own requirement without downloading it (~10GB each):

```bash
for t in 26.10-py3 26.09-py3 26.08-py3 26.07-py3 26.06-py3 26.05-py3 26.04-py3; do
  printf '%-12s ' "$t"
  docker buildx imagetools inspect "nvcr.io/nvidia/vllm:$t" --format '{{json .Image}}' \
    | grep -o 'CUDA_DRIVER_VERSION=[0-9.]*' | head -n1
done
nvidia-smi --query-gpu=driver_version --format=csv,noheader   # what this box has
```

Caveat: older tags ship older vLLM, which may not support Qwen4-35B-A3B's newer
`qwen4_moe` architecture at all. Updating the host driver through DGX OS's own system
update keeps the newest vLLM - prefer that if IT allows it.

**Before running:** a Hugging Face token (`export HUGGING_FACE_HUB_TOKEN=hf_...`) only if
you set `RUN_LLAMA=1` (Qwen4-35B-A3B itself is open, no token needed), and possibly an
NGC login (`docker login nvcr.io`) if the vLLM image pull is rejected as unauthorized.
Both are your own accounts to create - the scripts print exactly what's needed if either
is missing rather than failing silently.
