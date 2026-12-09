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

## Which vLLM image, and why

`02-run-vllm.sh` uses vLLM's own Qwen4 build, `vllm/vllm-openai:qwen4` (confirmed
working on spark-893e, 09 Dec 2026). NVIDIA's NGC image (`nvcr.io/nvidia/vllm`) does
not work here: every tag from 26.04 to 26.11 needs a newer driver (595-620) than the
newest NVIDIA ships for DGX Spark (580.x), and its vLLM 0.33 doesn't recognize Qwen4's
`qwen4_moe` architecture anyway. Qwen4 needs vLLM >= 0.36.0, per vLLM's recipe
(https://recipes.vllm.ai/Qwen/Qwen4-35B-A3B). Once 0.36.0 is released, switch with
`VLLM_IMAGE=vllm/vllm-openai:v0.36.0 ./02-run-vllm.sh`.

**Before running:** a Hugging Face token (`export HUGGING_FACE_HUB_TOKEN=hf_...`) only if
you set `RUN_LLAMA=1` (Qwen4-35B-A3B itself is open, no token needed). On a filtered
corporate network, these must be reachable first: `huggingface.co`, `*.hf.co`,
`*.xethub.hf.co` (where Hugging Face serves model files) and Docker Hub.
Both are your own accounts to create - the scripts print exactly what's needed if either
is missing rather than failing silently.
