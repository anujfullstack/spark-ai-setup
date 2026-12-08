# Running this on the Spark box

```bash
git clone https://github.com/anujfullstack/spark-ai-setup.git
cd spark-ai-setup/scripts
chmod +x *.sh          # git preserves the executable bit, but chmod again if it was lost in transit
./run_all.sh
```

That runs, in order: hardware discovery (00) → Docker/NVIDIA toolkit install (01) →
vLLM containers for Llama + Qwen (02) → LiteLLM Proxy, the per-person API front door
(03). It pauses once after discovery so you can sanity-check the hardware output before
anything installs.

Read `../SPARK_LLM_SETUP.md` section 8 first - it explains *why* the pieces fit together
this way, not just the commands.

**Before running:** a Hugging Face token (`export HUGGING_FACE_HUB_TOKEN=hf_...`) if you
want the gated Llama model pulled automatically, and possibly an NGC login
(`docker login nvcr.io`) if the vLLM image pull is rejected as unauthorized. Both are
your own accounts to create - the scripts print exactly what's needed if either is
missing rather than failing silently.
