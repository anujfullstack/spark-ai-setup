# Spark AI Box — Local Llama + Qwen Setup Plan

Status: **RDP access confirmed (08 Dec 2026). Hardware confirmed (08 Dec 2026): NVIDIA
DGX Spark, 128GB unified LPDDR5x.** Moving straight to a multi-user API setup (§8) since
the requirement is explicitly "people can come and use this via API, professionally," not
just a solo prototype. OS/driver/disk specifics still need confirming on the box itself —
run `00-discover.sh` (or the commands at the top of §8) and sanity-check against what's
assumed below, but model sizing can now proceed since the memory ceiling is known.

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

**Confirmed (08 Dec 2026): single DGX Spark, 128GB unified LPDDR5x.** That puts the
practical ceiling at ~200B params quantized — see §3 and §8 for what's actually sized
against this.

**Still `[CONFIRM with Mikael]` — doesn't block model sizing, but confirm before go-live:**
- OS currently installed (DGX OS / Ubuntu-based is standard) and current driver/CUDA version
- Whether this one box is single-user or shared with others beyond you (affects §8's
  per-key budgets)
- Storage available for model weights (models are 10s–100s of GB each) — run `df -h`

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

**Decision (08 Dec 2026): Qwen4-35B-A3B only, Llama made opt-in.** Originally planned to
run both side by side; explicitly decided to run Qwen4-35B-A3B alone instead, since 128GB
is comfortably enough for it by itself and it's the model this box is actually being
built for (coding/ops-adjacent tasks — fits "checking VMs"). Llama is still available,
just not started by default — see `scripts/02-run-vllm.sh`'s `RUN_LLAMA=1` flag.

**Qwen4-35B-A3B — CONFIRMED real (08 Dec 2026, checked directly against the Hugging
Face API, not secondary coverage).** `Qwen/Qwen4-35B-A3B` exists, public, not gated: 33
BF16 safetensors shards, model card states **"Model size 57B params."** The "35B" figure
in press coverage is the core transformer only — the real on-disk total also includes a
20B n-gram embedding + 2B MTP (multi-token prediction) component, so ~56.8B params total,
~114GB in full BF16. `Qwen/Qwen4-35B-A3B-FP8` — Qwen's **own** pre-quantized
checkpoint — also exists: ~56.8B params, mostly FP8 (53.5B) + a small BF16 remainder
(3.3B) → **~57-60GB on disk.** It's already post-trained/chat-ready (no separate
base/Instruct split exists for this model — `Qwen/Qwen4-35B-A3B-Instruct` does not
resolve on Hugging Face).

`scripts/02-run-vllm.sh` prefers the official `-FP8` checkpoint first (confirmed real,
smaller download, avoids trusting vLLM's generic on-the-fly FP8 quantization against this
model's non-standard n-gram-embedding/MTP components — a newer architecture, tagged
`qwen4_moe`, that a generic dynamic quantizer may not special-case correctly). It still
resolves dynamically against the Hugging Face API rather than hardcoding this outright,
as a safety net in case Qwen retags it later; `Qwen/Qwen3.6-35B-A3B[-FP8]` (confirmed to
be a separate, real, distinct model — not the same release under different branding, as
earlier coverage speculated) is kept as a last-resort fallback only.

**Resolved: 128GB has comfortable headroom for Qwen4-35B-A3B run alone** — ~57-60GB at
FP8, leaving **~68-70GB** for KV cache/OS. More conservative margin than earlier
(unconfirmed) estimates suggested, not less. This only gets tight if Llama is later
turned on alongside it at a large size — check actual on-disk weight size first in that
case (the script prints the `du -sh` command to do that).

- Mixture-of-Experts: only ~3B params active per token even though the full set is
  loaded in memory — fast inference despite the large total size, a good fit for Spark's
  memory-bandwidth-bound profile.
- Apache-2.0 licensed, multimodal (text/image/video), 1M-token context window (per
  Alibaba's own claims — not independently re-verified here).
- Reported #1 among 17 open-weight models (4B-40B class) on Artificial Analysis's index;
  reported strong on coding/agentic benchmarks (DeepSWE v1.1) — relevant to the "checking
  VMs" use case, but these are early, largely self-reported numbers — validate against
  the actual use case once running, don't take the ranking as settled.

Sources: [Qwen/Qwen4-35B-A3B on Hugging Face](https://huggingface.co/Qwen/Qwen4-35B-A3B), [Qwen/Qwen4-35B-A3B-FP8 on Hugging Face](https://huggingface.co/Qwen/Qwen4-35B-A3B-FP8), [Qwen4-35B-A3B release coverage](https://letsdatascience.com/news/alibaba-qwen-releases-open-weight-qwen4-35b-a3b-under-apache-dfa38350)

**Llama, if later enabled (`RUN_LLAMA=1`):** defaults to
`meta-llama/Llama-3.1-8B-Instruct` at full precision (~16GB) — deliberately small so it
can't threaten Qwen4's headroom. Size it up only after confirming Qwen4's actual on-disk
footprint.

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

Paste the output back and sanity-check it says 128GB and a Blackwell-class GPU, matching
what's confirmed above, before trusting the model defaults below - they're sized
specifically for that ceiling (§3), not for a smaller box. The scripts now default to
`meta-llama/Llama-3.3-70B-Instruct` + `Qwen/Qwen2.5-32B-Instruct`, both served with
`--quantization fp8` (§3 has the memory math: ~102GB of 128GB). Override via
`LLAMA_MODEL`/`QWEN_MODEL` env vars if this box turns out different from what's assumed,
or if load-testing says to size down.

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

### 4. Issue one API key per person (not one shared key) — `scripts/05-issue-key.sh`

For 5-7 named colleagues, that's 5-7 separate keys. The script calls LiteLLM's documented
`POST /key/generate` REST endpoint directly (confirmed against `docs.litellm.ai/docs/proxy/virtual_keys`
— `models`, `duration`, `max_budget` are all real, documented parameters):
```bash
./05-issue-key.sh brice 50 90d
```
Gives `brice` a key scoped to `qwen`, a $50 budget, and a 90-day expiry so stale keys
lapse instead of living forever. Verify it works before sending it on:
`./06-smoke-test.sh <the-key>` (§5 below covers the TLS path it tests over). Revoke via
the admin UI (`https://<spark-hostname>:8443/ui`, login with the master key) when
someone leaves the project.

### 5. TLS front door (`scripts/04-setup-tls.sh`) - closes the "bare HTTP" gap

A plain HTTP API, even VPN-only, was flagged above as a step short of professional - this
script actually closes it instead of leaving it as a reminder. It puts Caddy in front of
LiteLLM on port 8443, proxying to `litellm:4000` over the internal `spark-net` Docker
network:

```bash
cd scripts && ./04-setup-tls.sh
```

Defaults to Caddy's own locally-trusted CA (`tls internal` in `litellm/Caddyfile`) so it
works out of the box with zero cert setup. If Rexel has a real internal CA, drop its
cert/key under `litellm/certs/` and point the Caddyfile at them instead (comment in the
file shows where) - do this before wider rollout so colleagues' clients trust the
connection without manually importing Caddy's self-signed root.

### 6. Shared chat GUI for non-coders — Open WebUI, not LM Studio (`scripts/07-setup-open-webui.sh`)

**Decision (08 Dec 2026): Open WebUI, not LM Studio, for the GUI 5-7 people share.**
LM Studio was the first instinct, but checked directly against its own docs
(`lmstudio.ai/docs/developer/openai-api`, `lmstudio.ai/docs/app/api`): both pages frame
LM Studio strictly as a **server** (other apps point their `base_url` at *it*). Neither
documents any setting for LM Studio's own chat UI to point *outward* at a third-party
remote OpenAI-compatible endpoint — only unofficial community plugins do that, which
isn't appropriate for a production path 5-7 people depend on daily.

Open WebUI is LiteLLM's own documented pattern for exactly this (confirmed via
`docs.litellm.ai/docs/tutorials/openweb_ui`): a shared multi-user web GUI, each person
with their own login, in front of one LiteLLM backend. Per-person spend attribution for
GUI traffic (even though Open WebUI connects to LiteLLM with one shared service key) is
wired up via LiteLLM's documented header-forwarding (`general_settings.user_header_mappings`
in `litellm/config.yaml`, `ENABLE_FORWARD_USER_INFO_HEADERS=True` on Open WebUI) rather
than its Enterprise-only JWT/SSO path (confirmed to need a paid `LITELLM_LICENSE` + a
real IdP — overkill for 5-7 internal users). Note: there are unresolved community bug
reports of these headers not always reaching spend logs — verify against real Open WebUI
traffic, not just `06-smoke-test.sh` (which bypasses Open WebUI entirely).

```bash
./07-setup-open-webui.sh
```
Starts Open WebUI on `:8444` (separate port from the `:8443` API/admin path, so routes
never collide). First account created becomes its admin; create one per colleague after.

Sources: [LM Studio OpenAI-compat docs — server framing only](https://lmstudio.ai/docs/developer/openai-api), [LiteLLM's Open WebUI tutorial](https://docs.litellm.ai/docs/tutorials/openweb_ui), [LiteLLM's Open WebUI org/SSO rollout — confirmed Enterprise-only](https://docs.litellm.ai/docs/tutorials/openwebui_org_rollout)

### 7. Network boundary (non-negotiable per §5's guardrails)

- Firewall port **8443** (API/admin) and **8444** (Open WebUI) to the Sweden VPN/internal
  subnet only - never the open internet. Once both are confirmed working, firewall
  **4000** off entirely (even from the internal subnet) so there's no bare-HTTP path left.
- Port 8000 (vLLM) should not be reachable from anywhere except LiteLLM - the
  `spark-net` Docker network with no published host ports (step 2) already does this;
  nothing else needs to change here.

### 8. What colleagues actually get (the thing to send them)

API users:
```
Base URL: https://<spark-hostname>:8443/v1
Auth:     Authorization: Bearer <their-own-key>
```
Because LiteLLM speaks OpenAI's format, any OpenAI SDK works unmodified - Python:
```python
from openai import OpenAI
client = OpenAI(base_url="https://<spark-hostname>:8443/v1", api_key="<their-key>")
client.chat.completions.create(model="qwen", messages=[{"role": "user", "content": "..."}])
```

GUI users: `https://<spark-hostname>:8444` — their own Open WebUI login, no API key needed.

### 9. Still true from §5 - don't skip these just because the API now works

- Read-only by default; any write/execute capability is a separate, explicitly-reviewed step.
- Log everything through LiteLLM's own spend/usage logs (Postgres already captures this).
- Model weights only from official sources (Meta/Alibaba via Hugging Face, or NVIDIA's own catalog).

### 10. Real-world deployment finding (08 Dec 2026): Cisco Umbrella blocks outbound access

Hit during the actual first run on `spark-893e`, not a theoretical risk - documenting it
here since it blocks step 2 (`02-run-vllm.sh`) entirely until resolved, and will likely
also affect Docker image pulls in steps 2-4.

**Two separate problems, found in this order:**

1. **TLS interception.** `curl` to `huggingface.co` failed with "SSL certificate problem:
   unable to get local issuer certificate." Confirmed via
   `openssl s_client -connect huggingface.co:443 -servername huggingface.co` that the
   cert actually presented is issued by `Cisco Umbrella Secondary SubCA ams-SG`, not a
   real Hugging Face CA - the network re-signs all outbound TLS for inspection, and the
   box didn't trust that CA yet. **Fixed locally** by extracting the Umbrella cert(s) from
   the live handshake and adding them via `update-ca-certificates` (no IT ticket needed
   for this part - see `scripts/README.md` troubleshooting if this recurs on another box).

2. **Policy-level block, separate from #1.** Even after TLS trust was fixed, requests to
   `huggingface.co` got an HTTP 403 whose body was a JavaScript redirect to
   `block.opendns.com` - Cisco Umbrella's actual block page, meaning the domain is
   outright disallowed by network policy, not just intercepted. **This cannot be fixed
   from the box** - it needs an allow-list exception from IT/Network Security for:
   - `huggingface.co`, `cdn-lfs.huggingface.co`, `cdn-lfs-us-1.hf.co` (model weights -
     confirmed blocked)
   - `nvcr.io` (vLLM's image registry), `registry-1.docker.io` / `auth.docker.io` /
     `production.cloudflare.docker.com` (Docker Hub, for Caddy + Postgres images),
     `ghcr.io` (Open WebUI + LiteLLM images), `raw.githubusercontent.com` (LiteLLM's
     compose file) - not yet hit, but the same policy will almost certainly block these
     too once step 2 gets past Hugging Face.

**Status as of this writing: allow-list request sent to IT, awaiting action.** Don't
assume a fresh DGX Spark on this network can skip straight to `./run_all.sh` - budget
time for this step, and check `curl -sS -o /dev/null -w "HTTP %{http_code}\n"
https://huggingface.co` returns `200` before re-running `02-run-vllm.sh`.

---

*This file is a living plan — update it as facts get confirmed, don't just append new
info at the bottom.*
