# Spark AI — Internal LLM API + Chat GUI

A private, internal-only AI service running **Qwen4-35B-A3B** on an NVIDIA DGX Spark
(128GB unified memory), for 5-7 Rexel colleagues — both as an API (for scripts/apps) and
a shared chat GUI (for people who'd rather not write code). Nothing sent to it leaves the
internal network — no third-party cloud API is involved.

For the full planning history, open questions, and evidence behind each decision, see
[`SPARK_LLM_SETUP.md`](SPARK_LLM_SETUP.md). This file is the short version: what to run,
and how to use it.

## Architecture

```
                 5-7 colleagues
          ┌──────────┴──────────┐
     app/script              browser
          │ API key              │ own login
          ▼                      ▼
   Caddy :8443              Caddy :8444      <- TLS, two ports so routes never collide
          │                      │
          ▼                      ▼
  LiteLLM Proxy :4000  <───  Open WebUI       <- gateway: per-key budgets/limits/logs
          │                                      (API side) + per-person attribution
          ▼                                      via forwarded headers (GUI side)
     vLLM :8000 (internal only, never exposed)
          │
          ▼
    Qwen4-35B-A3B weights (local disk)
```

**Why each piece, with evidence** (not assumed — checked against primary sources):

| Piece | Why | Evidence |
|---|---|---|
| **vLLM** | Inference engine. NVIDIA's own documented path for Spark; continuous batching handles concurrent users far better than a single-session engine. | [NVIDIA's vLLM-on-Spark playbook](https://build.nvidia.com/spark/vllm/overview) |
| **LiteLLM** | API gateway. vLLM alone has no concept of a per-person key with its own budget/rate limit — everyone would share one secret with no usage attribution. | [LiteLLM virtual keys docs](https://docs.litellm.ai/docs/proxy/virtual_keys) — confirms `POST /key/generate`, `max_budget`, `tpm_limit`/`rpm_limit` are real, documented |
| **Open WebUI**, not LM Studio | LM Studio's chat UI can't point at a remote backend without an unofficial plugin — not production-appropriate for 5-7 people's daily tool. Open WebUI is LiteLLM's own documented multi-user GUI pattern. | [LM Studio docs — server-only framing](https://lmstudio.ai/docs/developer/openai-api), [LiteLLM's Open WebUI tutorial](https://docs.litellm.ai/docs/tutorials/openweb_ui) |
| **Caddy** | Real TLS. A bare HTTP API, even VPN-only, isn't professional — the key shouldn't travel in plaintext even internally. | — |
| **Qwen4-35B-A3B** | The model this box is built for (coding/ops-adjacent tasks — fits "checking VMs"). Confirmed real and well-sized. | [`Qwen/Qwen4-35B-A3B-FP8` on Hugging Face](https://huggingface.co/Qwen/Qwen4-35B-A3B-FP8) — official pre-quantized checkpoint, ~57GB on disk |

## Prerequisites

- NVIDIA DGX Spark, 128GB unified memory — confirmed hardware for this box: 20-core Arm
  CPU, Blackwell GPU with 5th-gen Tensor Cores, 273 GB/s memory bandwidth
  ([NVIDIA's own hardware page](https://docs.nvidia.com/dgx/dgx-spark/hardware.html))
- DGX OS / Ubuntu with Docker + NVIDIA Container Toolkit (script 01 installs these if
  missing)
- Qwen4-35B-A3B is open — no Hugging Face token needed. (Only needed if you later turn on
  the optional Llama sidekick, which is gated.)
- Possibly an NGC login (`docker login nvcr.io`) if the vLLM image pull is rejected
- **On a corporate network, confirm outbound access first.** Security appliances like
  Cisco Umbrella can both TLS-intercept *and* outright block `huggingface.co` and the
  Docker registries this setup pulls from - see Troubleshooting below. Hit this on the
  first real deployment; budget time for an IT allow-list request before assuming
  `./run_all.sh` will complete in one pass.

## Install (run on the Spark box itself)

Cloning this repo elsewhere doesn't execute anything remotely — this has to run in a
terminal on the Spark, over your RDP/SSH session.

```bash
git clone https://github.com/anujfullstack/spark-ai-setup.git
cd spark-ai-setup/scripts
chmod +x *.sh
./run_all.sh
```

That runs, in order:

| Step | Script | What it does |
|---|---|---|
| 0 | `00-discover.sh` | Prints GPU/memory/disk/OS — read-only, confirms the box matches the 128GB assumption everything else is sized against |
| 1 | `01-install-prereqs.sh` | Installs Docker + NVIDIA Container Toolkit if missing |
| 2 | `02-run-vllm.sh` | Resolves and starts Qwen4-35B-A3B's official FP8 checkpoint (auto-detected against Hugging Face's API — see `SPARK_LLM_SETUP.md` for why), on an isolated Docker network with no host ports published. `RUN_LLAMA=1` adds a small Llama sidekick, off by default |
| 3 | `03-run-litellm.sh` | Starts LiteLLM Proxy (Postgres-backed, so keys/spend survive restarts) |
| 4 | `04-setup-tls.sh` | Puts Caddy in front of LiteLLM for real TLS on `:8443` |
| 5 | `07-setup-open-webui.sh` | Starts Open WebUI, the shared chat GUI, on `:8444` |

`run_all.sh` pauses once after step 0 so you can sanity-check the hardware output before
anything installs. Each step is individually idempotent — re-run any one on its own if
something needs retrying. Skip TLS or the GUI with `SKIP_TLS=1` / `SKIP_GUI=1` (not
recommended — see the Guardrails section).

**First run downloads model weights** (~57GB) — this takes a while. Watch progress:

```bash
docker logs -f vllm-qwen
```

## Setup for API users (one key per person — never shared)

```bash
cd scripts
./05-issue-key.sh brice 50 90d
```

Prints a key scoped to `qwen`, with a $50 budget and a 90-day expiry (override both:
`./05-issue-key.sh brice 100 180d`). The key is shown once — LiteLLM stores it hashed, so
if it's lost, issue a new one rather than recovering it. Verify it works, end to end,
before sending it on:

```bash
./06-smoke-test.sh <the-key-just-printed>
```

Repeat `05-issue-key.sh` once per colleague — 5-7 people, 5-7 keys. Revoke via the admin
UI (`https://<spark-hostname>:8443/ui`, log in with the master key from `litellm/.env`)
when someone leaves.

### What to send API users

```
Base URL: https://<spark-hostname>:8443/v1
Auth:     Authorization: Bearer <their-own-key>
Model:    "qwen"
```

```python
from openai import OpenAI

client = OpenAI(base_url="https://<spark-hostname>:8443/v1", api_key="<their-own-key>")
response = client.chat.completions.create(
    model="qwen",
    messages=[{"role": "user", "content": "..."}],
)
print(response.choices[0].message.content)
```

```bash
curl https://<spark-hostname>:8443/v1/chat/completions \
  -H "Authorization: Bearer <their-own-key>" \
  -H "Content-Type: application/json" \
  -d '{"model": "qwen", "messages": [{"role": "user", "content": "..."}]}'
```

## Setup for GUI users (no API key needed)

```bash
cd scripts
./07-setup-open-webui.sh   # idempotent - safe to re-run if already running
```

Then open `https://<spark-hostname>:8444`. The first account created becomes the admin —
make that you, then create one account per colleague (Settings → Admin Panel → Users →
Add User). They log in with their own account and just chat — no key, no setup on their
end beyond trusting the TLS certificate once (see below).

## Certificate trust (both paths, first connection only)

Caddy uses its own locally-trusted CA by default (self-signed, zero setup). A new
client's first connection needs that CA trusted, or TLS verification fails:

```bash
docker compose -f ../litellm/docker-compose.yml exec caddy \
  cat /data/caddy/pki/authorities/local/root.crt
```

Distribute that root cert once, or — better, if Rexel has one — drop a real internal CA
cert/key under `litellm/certs/` and point `litellm/Caddyfile` at it instead (see the
comment in that file). Do the latter before wider rollout so nobody has to manually
import a cert.

## Guardrails (don't skip these because it now works)

- **Read-only by default.** The model answers from what it's given; it cannot run
  commands or change configs. Any write/execute capability is a separate, reviewed step.
- **Network boundary.** `:8443` and `:8444` only, firewalled to the Sweden VPN/internal
  subnet — never the open internet. Firewall off `:4000` (bare HTTP) once both TLS ports
  are confirmed working. vLLM's port is never exposed outside the Docker network.
- **No sensitive data leaves the box** — that's the point of self-hosting. Don't wire in
  an external API later without re-checking this.
- **Logging.** LiteLLM's Postgres backend captures per-key API usage/spend; GUI usage is
  attributed per logged-in Open WebUI person via forwarded headers (verify this against
  real traffic — there are unresolved community bug reports of it occasionally not
  reaching spend logs; see `SPARK_LLM_SETUP.md` §6).
- **Model provenance.** Only pull weights from Meta/Alibaba via Hugging Face, or
  NVIDIA's own catalog — never a random re-upload.

Full rationale and evidence for each of these is in [`SPARK_LLM_SETUP.md`](SPARK_LLM_SETUP.md).

## Troubleshooting

| Symptom | Check |
|---|---|
| `nvidia-smi` not found in `00-discover.sh` | Wrong box, or drivers missing — stop and confirm before proceeding |
| `02-run-vllm.sh` can't resolve any Qwen candidate | Qwen may have retagged the repo since 08 Dec 2026 — check `https://huggingface.co/models?search=qwen4-35b` and pass `QWEN_MODEL=<exact-repo-id>` |
| vLLM container exits immediately | `docker logs vllm-qwen` — usually an OOM, or a quantization error (FP8 support is inferred from the Blackwell architecture generation, not explicitly spelled out on NVIDIA's hardware page — this is the first real confirmation either way) |
| `docker compose` can't find a service | Check `litellm/docker-compose.yml` (downloaded fresh from upstream) still has services literally named `litellm`/`caddy`; fix the override file if upstream renamed one |
| `06-smoke-test.sh` fails | That container likely isn't done loading weights yet, or crashed — check its logs |
| A client rejects the TLS certificate | They haven't trusted Caddy's root CA yet — see the certificate-trust note above |
| Open WebUI spend not showing per-person in LiteLLM logs | Known rough edge — see the Guardrails/logging note above |
| `curl`/`docker pull` fails with `SSL certificate problem: unable to get local issuer certificate` | A corporate security appliance (e.g. Cisco Umbrella) is TLS-intercepting outbound traffic. Confirm with `openssl s_client -connect huggingface.co:443 -servername huggingface.co \| openssl x509 -noout -issuer` — if the issuer isn't a real public CA, extract that cert from the handshake and trust it via `update-ca-certificates` (see `SPARK_LLM_SETUP.md` §10 for the exact one-liner used on `spark-893e`) |
| `huggingface.co` (or a Docker registry) returns `403` whose body redirects to `block.opendns.com` | Not a cert issue — this is a network **policy** block, same appliance, one level up. Nothing fixable from the box; get IT/Network Security to allow-list `huggingface.co`, `cdn-lfs.huggingface.co`, `cdn-lfs-us-1.hf.co`, `nvcr.io`, `registry-1.docker.io`, `auth.docker.io`, `production.cloudflare.docker.com`, `ghcr.io`, `raw.githubusercontent.com` — see `SPARK_LLM_SETUP.md` §10 |
