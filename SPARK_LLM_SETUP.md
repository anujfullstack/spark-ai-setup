# Spark AI Box — Local Llama + Qwen Setup Plan

Status: **RDP access confirmed (08 Dec 2026).** Moving straight to a multi-user API setup
(§8) since the requirement is now explicitly "people can come and use this via API," not
just a solo prototype. Hardware/OS still need confirming on the box itself — run the
commands at the top of §8 first and fill in the `[CONFIRM]` marks below before picking
exact model sizes.

---

## 1. What this is, from the Teams thread (04 Dec 2026)

- **Device:** referred to as "the Spark". Almost certainly an **NVIDIA DGX Spark** — a
  desk-side AI appliance built for exactly this use case (local LLM inference, no cloud).
  `[CONFIRM with Mikael: exact model/config — see §2]`
- **Location / network:** on Rexel's **Sweden** network (WLAN). Not reachable from where
  you are without VPN.
- **People involved:**
  - **Mikael Almstedt** — has physical/infra access, plugged the box in, confirmed it's
    "up and reachable via SSH/RDP" (as of Fri 7:28pm), enabled Remote Desktop to it.
  - **Urban Falk** — your manager; said he'll provide you credentials once VPN + Sweden
    WLAN access is resolved; said "we will be working over the weekend on it".
  - **Brice Giboudeau** — on the broader thread, availability uncertain.
  - **You (Anuj)** — per Mikael (Fri 8:57pm): *"Anuj got all the details earlier, so as
    soon as the connectivity with VPN is solved he can log in to it."* So the server
    name/local IP and login details should already be in your hands or inbox —
    `[CONFIRM: locate these — check email/Teams DMs from Mikael before asking again]`.
- **Blocker:** VPN access to reach the Sweden network. Mikael said plainly *"I don't know
  how"* to solve this — so this is on you/Urban, not something Mikael will hand you.
- **Goal:** install **Llama** and **Qwen** models on it, to be used **internally** for
  tasks like checking VMs and similar operational cases, with proper guardrails.

---

## 2. Hardware — what to confirm, and why it matters

If this is an NVIDIA DGX Spark, the configuration determines which models are realistic:

| Variant | Unified memory | Practical model ceiling |
|---|---|---|
| DGX Spark 64GB | 64 GB LPDDR5x, 273 GB/s | ~100B params (quantized) |
| DGX Spark 128GB | 128 GB LPDDR5x, 273 GB/s | ~200B params (quantized) |
| Two linked Sparks | 256 GB combined (per NVIDIA) | up to ~405B params |

Shared specs (128GB variant, per NVIDIA's own docs): 20-core Arm CPU (10x Cortex-X925 +
10x Cortex-A725), 5th-gen Tensor Cores with FP4 support (~1 petaFLOP AI compute), 1TB or
4TB self-encrypting NVMe, Wi-Fi 7 / 10GbE / ConnectX-7 networking.

**`[CONFIRM with Mikael before picking models`:**
- Exact Spark model/memory config (64GB vs 128GB vs dual)
- OS currently installed (DGX OS / Ubuntu-based is standard)
- Whether it's single-user or will be shared with others beyond you
- Storage available for model weights (models are 10s–100s of GB each)

Source: [NVIDIA DGX Spark hardware overview](https://docs.nvidia.com/dgx/dgx-spark/hardware.html), [NVIDIA DGX Spark product page](https://www.nvidia.com/en-us/products/workstations/dgx-spark.md)

---

## 3. Serving stack — options, and which to pick

| Tool | Best for | Notes |
|---|---|---|
| **Ollama** | Fastest to get started, prototyping, single-user | Simple `ollama pull / run`. NVIDIA ships Ollama-based playbooks (e.g. Open WebUI + Ollama) too. Easiest path for a first working demo. |
| **vLLM** | Production, multiple concurrent users/requests, best throughput | NVIDIA's own June 2026 vLLM blog explicitly covers DGX Spark: official vLLM container, Spark-specific runtime flags, OpenAI-compatible endpoint (`localhost:8000/v1`) so existing client code just points at it. Recommended once this moves past "just me testing". |
| **TensorRT-LLM / NIM / SGLang / llama.cpp** | Specialized cases | All listed as official NVIDIA Spark playbooks at build.nvidia.com/spark; worth a look later, not needed for v1. |

**Recommendation:** start with **Ollama** to get Llama and Qwen running and prove the
use case works at all (fastest path to a demo). If this becomes a shared internal tool
used by more than you, or needs to serve multiple requests at once, move the same
models to **vLLM**, which is what NVIDIA specifically validates for Spark.

Sources: [vLLM on DGX Spark](https://vllm.ai/blog/2026-06-01-vllm-dgx-spark), [NVIDIA vLLM Spark playbook](https://build.nvidia.com/spark/vllm/overview), [NVIDIA Spark playbooks](https://build.nvidia.com/spark)

**Model picks to start with** (confirm exact versions/license terms when you pull them —
model catalogs move fast, don't hardcode a version here):
- A **Llama** instruct model sized to fit comfortably in whatever memory §2 confirms
  (leave headroom — don't run right at the ceiling).
- A **Qwen** instruct model, same sizing logic. Qwen models are commonly used
  specifically for coding/ops-adjacent tasks, which fits "checking VMs".

**Candidate raised by Brice (04 Dec 2026): Qwen4-35B-A3B.** Checked, and it's real and
recent — Alibaba's first open-weight Qwen4 release, same day. Worth taking seriously:
- Mixture-of-Experts: 35B total params but only ~3B active per request, so it runs fast
  despite the large total size — a good fit for Spark's memory/compute balance.
- Apache-2.0 licensed, multimodal (text/image/video), 1M-token context window.
- Ranked #1 among 17 open-weight models (4B-40B class) on Artificial Analysis's index;
  specifically strong on coding/agentic benchmarks (DeepSWE v1.1) — relevant for an
  "operations agent" use case.
- Caveat: it's the first Qwen4 release, independent head-to-head benchmarks against
  rivals are still thin — treat early claims as promising, not proven, until it's been
  run against the actual use case here.
- Alibaba has said more open-weight Qwen4 sizes are coming, unspecified — worth
  rechecking before finalizing, in case a better-sized variant lands before you start.

Source: [Qwen4-35B-A3B release coverage](https://www.online-tech-tips.com/alibaba-qwen4-35b-a3b-open-weight-model/), [Alibaba Qwen4-35B-A3B under Apache-2.0](https://letsdatascience.com/news/alibaba-qwen-releases-open-weight-qwen4-35b-a3b-under-apache-dfa38350)

**Important: don't assume RTX 5090 benchmarks transfer to the Spark.** Brice shared a
figure of ~150 tok/s at 256k context on an RTX 5090 (06 Dec 2026). Checked: that's a
plausible community number (reports range ~128–267 tok/s depending on quant/engine, no
single official figure), but it's **not predictive of Spark performance**:
- RTX 5090: GDDR7 VRAM, ~1.8 TB/s memory bandwidth.
- DGX Spark: unified LPDDR5x, **273 GB/s** — roughly **6-7x less bandwidth**.
- MoE models like Qwen4-35B-A3B are memory-bandwidth-bound (active experts streamed
  every token), so **expect meaningfully fewer tokens/sec on the Spark than on a 5090**,
  even though the Spark can fit larger models/longer context without VRAM offloading
  tricks a 5090 would need.
- **Net trade-off:** Spark = fits more, runs slower per token. 5090 = fits less, runs
  faster per token. Benchmark on the actual Spark once you have access — don't plan
  throughput numbers around 5090 figures.

---

## 4. The actual use case: "checking VMs or other cases"

Before writing any code against this box, nail down specifics with Urban/Mikael:

- **What does "checking VMs" mean concretely?** Reading logs? Checking config drift?
  Summarizing status? Answering "is this VM healthy" from metrics? The answer changes
  the whole design — a read-only Q&A assistant is a very different build from something
  that can act on a VM.
- **What data does it need to see?** VM names, IPs, logs, configs — does any of that
  count as sensitive/restricted data that shouldn't leave the Sweden network boundary?
  (This is actually an argument *for* self-hosting instead of a cloud API — keep it that
  way in the design.)
- **Who else will use it?** Just you, the infra team, a wider audience? Changes the
  access-control requirements below.

---

## 5. Guardrails and best practices (draft — refine once §4 is answered)

**Principle: read-only by default, human approves anything else.**

- **No write/execute access from the model by default.** If the assistant can read VM
  logs/status to answer questions, that's low-risk. The moment it can run a command,
  restart a service, or change a config, that's a different risk tier — require an
  explicit human-approved action for every write, the same pattern the `rexel_jira`
  tool already uses (draft → preview → explicit approval → act).
- **Network isolation.** Keep the Spark's exposure to the rest of the network as narrow
  as possible — it should reach what it needs to read (e.g. monitoring/log sources) and
  nothing it doesn't. Don't expose its API port to the open internet; Sweden-network/VPN
  only, same boundary it already sits behind.
- **Treat anything the model reads as untrusted input.** If it's summarizing VM logs,
  config files, or ticket text, that content could contain text crafted to manipulate
  the model (prompt injection) — never let model output directly trigger an action
  without a human in the loop checking it first.
- **Access control on the tool itself**, not just the network: who can query it, and is
  that logged? Treat it like any other internal tool with real credentials — a query
  log is cheap insurance.
- **No sensitive data leaves the box.** The whole point of self-hosting is that
  hostnames, IPs, internal logs etc. never go to a third-party API. Don't undermine that
  by wiring in an external service later without re-checking this.
- **Model provenance.** Pull Llama/Qwen weights from the official sources only
  (Meta/Alibaba via Hugging Face or NVIDIA's own catalog on build.nvidia.com) — don't use
  a random re-upload.
- **Patch/update cadence.** Decide who's responsible for updating the serving stack
  (Ollama/vLLM) and models, since this isn't a managed cloud service — it's now
  infrastructure Rexel owns and has to maintain.
- **Logging and rollback.** Log what the assistant was asked and what it answered/did,
  at least for anything beyond read-only Q&A, so a bad outcome can be traced and the
  pattern fixed.

---

## 6. Step-by-step plan once access clears

1. **Confirm connectivity.** VPN up → reach Sweden WLAN → SSH/RDP to the Spark using the
   credentials Mikael says you already have.
2. **Confirm hardware/OS** (§2) — this decides model sizing, nothing else proceeds until
   this is known.
3. **Install Ollama**, pull one small Llama model and one small Qwen model, confirm both
   respond to a basic prompt locally on the box.
4. **Nail down the actual use case** (§4) with Urban/Mikael — what "checking VMs" means,
   concretely, and what data sources it needs.
5. **Build a minimal read-only prototype** against that one concrete use case — no
   write access yet.
6. **Review guardrails (§5) against the real design**, not the draft above, once the
   actual data sources and access pattern are known.
7. **Only then** consider vLLM / wider access / any write capability, each as its own
   explicit step with its own review.

---

## 7. Open questions to raise with Urban / Mikael

- [ ] Exact Spark hardware config (memory size, single vs dual unit)
- [ ] OS and current state of the box (what Mikael already installed, if anything)
- [ ] Where are "the details [Anuj] got earlier" — confirm you can find the
      hostname/IP/credentials before VPN is even solved, so nothing blocks on day one
- [ ] Concrete definition of "checking VMs" — first real use case to build against
- [ ] Who else needs access to this box or the assistant once it's running
- [ ] Any data classification rules for what the Sweden network / VM logs contain

---

## 8. Professional multi-user API setup (RDP access confirmed, 08 Dec 2026)

**Goal restated:** not just "I can run a model" — a stable internal API that colleagues
get their own key for, with rate limits, usage logs, and no shared secrets.

**Architecture:**

```
Colleagues' apps/scripts
        |  HTTPS, per-person API key
        v
  LiteLLM Proxy  (port 4000)  <- the "front door": auth, per-key rate limits/budgets,
        |                         usage logging, OpenAI-compatible for every client,
        |                         admin UI to issue/revoke keys
        v
  vLLM server(s)  (port 8000, localhost only - never exposed directly)
        |
        v
  Llama + Qwen model weights (local disk)
```

Why this shape, not just raw vLLM: vLLM alone has no concept of "per-person API key with
its own rate limit" - everyone would share one secret with no usage attribution. LiteLLM
Proxy sits in front specifically to add that (verified against LiteLLM's own docs,
Dec 2026): it speaks OpenAI's API format to every client, forwards to vLLM via a plain
`api_base: http://localhost:8000/v1` entry in its config, and issues **virtual keys**
(`litellm`/`lite keys generate`) each with its own model access list, requests-per-minute
limit, and spend budget - exactly "people come and use it via API" without everyone
sharing one credential.

### 0. Everything below is now scripted - `scripts/run_all.sh`

Clone this repo **on the Spark box itself** and run it there - see `scripts/README.md`
for the exact commands. git push/clone moves files; it does not execute anything
remotely, so this still has to be run from a terminal on `RexelWorkParis`.

`run_all.sh` runs steps 1-4 below in order, pausing once after hardware discovery so you
can sanity-check the output (GPU/memory/disk/OS) before anything installs. The commands
are kept below too, for reference or to run one step at a time instead of all at once.

```bash
nvidia-smi                 # GPU, driver, CUDA version
free -h                    # unified memory available
df -h                      # disk space for model weights
cat /etc/os-release        # DGX OS / Ubuntu version
nproc                      # CPU core count
```

Paste the output back before finalizing exact model sizes in step 3 - sizing against the
wrong memory ceiling is the one mistake that's annoying to walk back later. The scripts
default to small/open models (Llama-3.1-8B-Instruct, Qwen2.5-7B-Instruct) precisely so
they run safely before that confirmation happens - override via `LLAMA_MODEL`/
`QWEN_MODEL` env vars once hardware is confirmed and bigger models make sense.

### 1. Install Docker + NVIDIA Container Toolkit (if not already present)

DGX OS usually ships both. Confirm with:
```bash
docker --version && nvidia-ctk --version
```
If missing, follow NVIDIA's own DGX OS setup docs rather than a generic Docker guide -
the container toolkit has to match the DGX's driver.

### 2. Run vLLM (NVIDIA's own Spark-validated container)

```bash
docker run -d --name vllm-llama \
  --gpus all --restart unless-stopped \
  -v ~/.cache/huggingface:/root/.cache/huggingface \
  -p 127.0.0.1:8000:8000 \
  nvcr.io/nvidia/vllm:latest \
  --model meta-llama/<pick exact Llama instruct tag once §2 is confirmed> \
  --served-model-name llama \
  --host 0.0.0.0 --port 8000
```
Bound to `127.0.0.1` on purpose - only LiteLLM (same box) talks to it directly; nothing
else reaches port 8000. Repeat with a second container (different `--served-model-name`,
different port, e.g. 8001) for the Qwen model if running both side by side; LiteLLM can
route to both from one config.

### 3. Run LiteLLM Proxy (Docker Compose, with Postgres - keeps keys/spend across restarts)

```bash
mkdir -p ~/spark-llm-proxy && cd ~/spark-llm-proxy
curl -sSLO https://github.com/BerriAI/litellm/raw/main/litellm/deploy/compose/docker-compose.yml
printf 'LITELLM_MASTER_KEY=sk-%s\nLITELLM_SALT_KEY=sk-%s\n' "$(openssl rand -hex 32)" "$(openssl rand -hex 32)" > .env
```
Keep `.env` - if `LITELLM_SALT_KEY` is ever regenerated, previously-stored keys become
unreadable. Then write `config.yaml` next to it:
```yaml
model_list:
  - model_name: llama
    litellm_params:
      model: openai/llama
      api_base: http://vllm-llama:8000/v1
      api_key: "dummy"      # vLLM container has no auth of its own; network isolation handles that
  - model_name: qwen
    litellm_params:
      model: openai/qwen
      api_base: http://vllm-qwen:8001/v1
      api_key: "dummy"
```
Then:
```bash
LITELLM_ENV_FILE=.env docker compose up -d
```
Proxy is now on `http://<spark-hostname>:4000`.

### 4. Issue one API key per person (not one shared key)

Via the admin UI (`http://<spark-hostname>:4000/ui`, login with the master key) or CLI:
```bash
lite keys generate --models llama,qwen --duration 90d --key-alias brice --spend 50
```
Give each colleague their own key, a sane `--spend` budget, and `--duration` so stale
keys expire instead of living forever. Revoke with `lite keys delete` when someone leaves
the project.

### 5. Network boundary (non-negotiable per §5's guardrails)

- Firewall port 4000 to the Sweden VPN/internal subnet only - never the open internet.
- Port 8000/8001 (vLLM) should not be reachable from anywhere except the proxy itself
  (`127.0.0.1` binding in step 2 already does this).
- If Rexel has an internal CA, put Nginx or Caddy in front of LiteLLM for real TLS before
  calling this "done" - a bare HTTP API, even VPN-only, is a step short of professional.

### 6. What colleagues actually get (the thing to send them)

```
Base URL: https://<spark-hostname>:4000/v1
Auth:     Authorization: Bearer <their-own-key>
```
Because LiteLLM speaks OpenAI's format, any OpenAI SDK works unmodified - Python:
```python
from openai import OpenAI
client = OpenAI(base_url="https://<spark-hostname>:4000/v1", api_key="<their-key>")
client.chat.completions.create(model="qwen", messages=[{"role": "user", "content": "..."}])
```

### 7. Still true from §5 - don't skip these just because the API now works

- Read-only by default; any write/execute capability is a separate, explicitly-reviewed step.
- Log everything through LiteLLM's own spend/usage logs (Postgres already captures this).
- Model weights only from official sources (Meta/Alibaba via Hugging Face, or NVIDIA's own catalog).

---

*This file is a living plan — update it as facts get confirmed, don't just append new
info at the bottom.*
