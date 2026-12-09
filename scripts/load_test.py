#!/usr/bin/env python3
"""Load test for the Spark AI stack: N simulated users sending a fixed total request
rate through the full HTTPS path (Caddy :8443 -> LiteLLM -> vLLM -> Qwen4).

Open-loop: requests are sent on schedule whether or not earlier ones have finished,
like real users who don't wait for each other - so if the server can't keep up, the
queue (and response time) visibly grows instead of the test quietly slowing down.

Standard library only. Normally run via 08-load-test.sh, which issues one temporary
LiteLLM key per simulated user so per-user usage also shows in the LiteLLM admin UI.

Writes results.csv, summary.json and report.html (charts, open in any browser).
"""
import argparse
import csv
import json
import math
import os
import random
import ssl
import sys
import threading
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime

PROMPTS = [
    "Write a short, polite email to a customer explaining that their order is delayed by one week.",
    "Summarize the benefits of LED lighting for a warehouse in 5 bullet points.",
    "Translate to Swedish, business tone: 'Thank you for your order. Delivery is planned for next Tuesday.'",
    "Write an Excel formula that sums column C where column A equals 'Stockholm'.",
    "Explain in three sentences what a circuit breaker does.",
    "Give me 5 subject lines for a newsletter about energy-efficient buildings.",
    "Write a SQL query that returns the top 10 customers by total order value in 2026.",
    "What should a checklist for receiving goods at a warehouse include? Keep it short.",
    "Rewrite more professionally: 'hey, the cables u ordered are late, sorry, will come soon'.",
    "Explain the difference between AC and DC in simple terms for a new salesperson.",
    "Draft a 3-sentence summary of a meeting where we agreed to move the product launch to March.",
    "List 5 questions to ask a customer who wants to install solar panels.",
]


def percentile(values, p):
    if not values:
        return None
    s = sorted(values)
    k = (len(s) - 1) * p / 100.0
    f = int(k)
    c = min(f + 1, len(s) - 1)
    return s[f] + (s[c] - s[f]) * (k - f)


def one_request(base, user, key, prompt, max_tokens, t0, ctx, timeout):
    body = json.dumps({
        "model": "qwen",
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "stream": True,
        "stream_options": {"include_usage": True},
    }).encode()
    req = urllib.request.Request(
        base.rstrip("/") + "/chat/completions", data=body,
        headers={"Authorization": "Bearer " + key, "Content-Type": "application/json"})
    start = time.monotonic()
    rec = {"user": user, "start": start - t0, "ttft": None, "latency": None,
           "tokens": 0, "ok": False, "error": ""}
    chunks = 0
    try:
        with urllib.request.urlopen(req, context=ctx, timeout=timeout) as resp:
            for raw in resp:
                line = raw.decode("utf-8", "replace").strip()
                if not line.startswith("data:"):
                    continue
                data = line[5:].strip()
                if data == "[DONE]":
                    break
                try:
                    chunk = json.loads(data)
                except ValueError:
                    continue
                choices = chunk.get("choices") or []
                if choices:
                    delta = choices[0].get("delta") or {}
                    if delta.get("content") or delta.get("reasoning_content") or delta.get("reasoning"):
                        chunks += 1
                        if rec["ttft"] is None:
                            rec["ttft"] = time.monotonic() - start
                usage = chunk.get("usage")
                if usage and usage.get("completion_tokens"):
                    rec["tokens"] = usage["completion_tokens"]
        if not rec["tokens"]:
            rec["tokens"] = chunks  # vLLM streams ~1 token per chunk
        rec["ok"] = True
    except urllib.error.HTTPError as e:
        rec["error"] = "HTTP %d" % e.code
    except Exception as e:  # timeouts, resets - all count as failures
        rec["error"] = (type(e).__name__ + ": " + str(e))[:160]
    rec["latency"] = time.monotonic() - start
    return rec


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--keys-file", required=True, help="lines of '<user-name> <api-key>'")
    ap.add_argument("--base", default="https://localhost:8443/v1")
    ap.add_argument("--rpm", type=float, default=150, help="total requests per minute, all users")
    ap.add_argument("--minutes", type=float, default=5)
    ap.add_argument("--max-tokens", type=int, default=400)
    ap.add_argument("--timeout", type=float, default=300)
    ap.add_argument("--bucket", type=int, default=10, help="chart bucket size in seconds")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    keys = []
    with open(a.keys_file) as fh:
        for line in fh:
            parts = line.split()
            if len(parts) >= 2:
                keys.append((parts[0], parts[1]))
    if not keys:
        sys.exit("No keys in " + a.keys_file)

    os.makedirs(a.out, exist_ok=True)
    ctx = ssl.create_default_context()
    ctx.check_hostname = False          # Caddy's internal cert; this is our own box
    ctx.verify_mode = ssl.CERT_NONE

    total = int(round(a.rpm * a.minutes))
    interval = 60.0 / a.rpm
    started_at = datetime.now()
    print("Load test: %d users, %g requests/min total, %g min -> %d requests, max %d tokens each"
          % (len(keys), a.rpm, a.minutes, total, a.max_tokens))
    print("Target: %s\n" % a.base)

    results, lock = [], threading.Lock()
    counters = {"done": 0, "failed": 0}

    def on_done(fut):
        r = fut.result()
        with lock:
            results.append(r)
            counters["done"] += 1
            if not r["ok"]:
                counters["failed"] += 1

    def progress(sent):
        el = time.monotonic() - t0
        with lock:
            d, f = counters["done"], counters["failed"]
        sys.stdout.write("\r  %4.0fs  sent %d/%d   finished %d   failed %d   in progress %d   "
                         % (el, sent, total, d, f, sent - d))
        sys.stdout.flush()

    t0 = time.monotonic()
    last_print = 0.0
    with ThreadPoolExecutor(max_workers=256) as ex:
        for i in range(total):
            delay = t0 + i * interval - time.monotonic()
            if delay > 0:
                time.sleep(delay)
            user, key = keys[i % len(keys)]
            fut = ex.submit(one_request, a.base, user, key, random.choice(PROMPTS),
                            a.max_tokens, t0, ctx, a.timeout)
            fut.add_done_callback(on_done)
            if time.monotonic() - last_print >= 2:
                progress(i + 1)
                last_print = time.monotonic()
        while True:
            progress(total)
            with lock:
                if counters["done"] >= total:
                    break
            time.sleep(2)
    print("\n")

    results.sort(key=lambda r: r["start"])
    ok = [r for r in results if r["ok"]]
    lat = [r["latency"] for r in ok]
    ttft = [r["ttft"] for r in ok if r["ttft"] is not None]
    span = max(r["start"] + r["latency"] for r in results)
    tok_total = sum(r["tokens"] for r in ok)
    per_req_tps = [r["tokens"] / (r["latency"] - r["ttft"]) for r in ok
                   if r["ttft"] is not None and r["latency"] - r["ttft"] > 0.05 and r["tokens"] > 1]

    first = [r["latency"] for r in ok if r["start"] < 60]
    last = [r["latency"] for r in ok if r["start"] >= a.minutes * 60 - 60]
    success_rate = 100.0 * len(ok) / len(results)
    achieved_rpm = len(ok) / (span / 60.0)
    if success_rate < 99:
        verdict = ("Some requests failed (%.1f%% succeeded). See the error table - the server or "
                   "gateway rejected or timed out requests at this load." % success_rate)
        verdict_level = "critical"
    elif first and last and percentile(last, 50) > 2 * percentile(first, 50) + 2:
        verdict = ("Overloaded: requests arrived faster than they were answered, so a queue built up "
                   "and response time kept growing (median %.1fs in the first minute, %.1fs in the last). "
                   "Sustainable rate is below %g requests/min at this answer length."
                   % (percentile(first, 50), percentile(last, 50), a.rpm))
        verdict_level = "warning"
    else:
        verdict = ("Kept up: all requests answered and response time stayed stable for the whole test "
                   "(median %.1fs, 95%% within %.1fs)." % (percentile(lat, 50), percentile(lat, 95)))
        verdict_level = "good"

    nb = max(1, int(math.ceil(span / a.bucket)))
    sent_b, done_b, tok_b = [0] * nb, [0] * nb, [0] * nb
    for r in results:
        sent_b[min(nb - 1, int(r["start"] // a.bucket))] += 1
        if r["ok"]:
            j = min(nb - 1, int((r["start"] + r["latency"]) // a.bucket))
            done_b[j] += 1
            tok_b[j] += r["tokens"]
    scale = 60.0 / a.bucket
    buckets = [{"t": (j + 0.5) * a.bucket, "sent_rpm": sent_b[j] * scale,
                "done_rpm": done_b[j] * scale, "tps": tok_b[j] / a.bucket} for j in range(nb)]

    users = []
    for name, _ in keys:
        mine = [r for r in results if r["user"] == name]
        mine_ok = [r["latency"] for r in mine if r["ok"]]
        users.append({"user": name, "requests": len(mine), "ok": len(mine_ok),
                      "avg": (sum(mine_ok) / len(mine_ok)) if mine_ok else 0,
                      "p95": percentile(mine_ok, 95) or 0,
                      "tokens": sum(r["tokens"] for r in mine if r["ok"])})

    errors = {}
    for r in results:
        if not r["ok"]:
            errors[r["error"]] = errors.get(r["error"], 0) + 1

    summary = {
        "started": started_at.strftime("%Y-%m-%d %H:%M"), "base": a.base,
        "users": len(keys), "target_rpm": a.rpm, "minutes": a.minutes, "max_tokens": a.max_tokens,
        "sent": len(results), "ok": len(ok), "failed": len(results) - len(ok),
        "success_rate": success_rate, "achieved_rpm": achieved_rpm, "duration_s": span,
        "lat_p50": percentile(lat, 50), "lat_p95": percentile(lat, 95), "lat_max": max(lat) if lat else None,
        "ttft_p50": percentile(ttft, 50), "ttft_p95": percentile(ttft, 95),
        "tokens_total": tok_total, "throughput_tps": tok_total / span,
        "per_request_tps_p50": percentile(per_req_tps, 50),
        "verdict": verdict, "verdict_level": verdict_level,
    }

    with open(os.path.join(a.out, "results.csv"), "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["user", "start_s", "time_to_first_token_s", "response_time_s", "output_tokens", "ok", "error"])
        for r in results:
            w.writerow([r["user"], "%.2f" % r["start"], "" if r["ttft"] is None else "%.3f" % r["ttft"],
                        "%.3f" % r["latency"], r["tokens"], r["ok"], r["error"]])
    with open(os.path.join(a.out, "summary.json"), "w") as fh:
        json.dump(summary, fh, indent=2)

    data = {"summary": summary, "bucket_s": a.bucket, "buckets": buckets, "users": users,
            "errors": sorted(errors.items(), key=lambda kv: -kv[1]),
            "requests": [{"user": r["user"], "start": round(r["start"], 2), "latency": round(r["latency"], 3),
                          "ttft": None if r["ttft"] is None else round(r["ttft"], 3),
                          "tokens": r["tokens"], "ok": r["ok"], "error": r["error"]} for r in results]}
    html = REPORT.replace("__DATA__", json.dumps(data).replace("</", "<\\/"))
    with open(os.path.join(a.out, "report.html"), "w", encoding="utf-8") as fh:
        fh.write(html)

    def f(v, unit=""):
        return "-" if v is None else ("%.1f%s" % (v, unit))
    print("RESULT: " + verdict)
    print()
    print("  Requests          %d sent, %d answered, %d failed (%.1f%% success)"
          % (len(results), len(ok), len(results) - len(ok), success_rate))
    print("  Answered rate     %.0f per minute (target %g)" % (achieved_rpm, a.rpm))
    print("  Response time     median %s, 95%% within %s, slowest %s"
          % (f(summary["lat_p50"], "s"), f(summary["lat_p95"], "s"), f(summary["lat_max"], "s")))
    print("  First token       median %s, 95%% within %s" % (f(summary["ttft_p50"], "s"), f(summary["ttft_p95"], "s")))
    print("  Throughput        %.0f output tokens/s total; %s tokens/s per answer (median)"
          % (summary["throughput_tps"], f(summary["per_request_tps_p50"])))
    print()
    print("Report with charts: " + os.path.join(a.out, "report.html"))


REPORT = r"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Load test report - Spark AI</title>
<style>
.viz-root{color-scheme:light;
  --page:#f9f9f9;--surface-1:#ffffff;--text-primary:#191919;--text-secondary:#666666;
  --grid:#e7e7e7;--axis:#c2c2c2;--border:rgba(11,11,11,.10);
  --series-1:#257de0;--series-2:#f47230;
  --good:#0aac23;--good-text:#006c10;--warning:#fbb315;--critical:#dc3c3d}
@media (prefers-color-scheme:dark){.viz-root{color-scheme:dark;
  --page:#0b0b0b;--surface-1:#191919;--text-primary:#efefef;--text-secondary:#9c9c9c;
  --grid:#303030;--axis:#474747;--border:rgba(255,255,255,.10);
  --series-1:#338ced;--series-2:#e76624;--good-text:#53c556}}
*{box-sizing:border-box}
body{margin:0;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}
.viz-root{background:var(--page);color:var(--text-primary);min-height:100vh;padding:32px 24px 48px}
.wrap{max-width:1040px;margin:0 auto}
h1{font-size:24px;margin:0 0 4px;font-weight:650}
h2{font-size:16px;margin:0 0 2px;font-weight:600}
.sub{color:var(--text-secondary);font-size:14px;margin:0 0 20px}
.verdict{display:flex;gap:10px;align-items:flex-start;background:var(--surface-1);border:1px solid var(--border);
  border-radius:12px;padding:14px 16px;margin-bottom:20px;font-size:15px;line-height:1.45}
.verdict .ic{flex:none;width:22px;height:22px;border-radius:50%;display:grid;place-items:center;
  font-size:13px;font-weight:700;color:#fff}
.verdict.good .ic{background:var(--good)} .verdict.warning .ic{background:var(--warning);color:#0b0b0b}
.verdict.critical .ic{background:var(--critical)}
.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:12px;margin-bottom:20px}
.tile{background:var(--surface-1);border:1px solid var(--border);border-radius:12px;padding:14px 16px}
.tile .k{font-size:13px;color:var(--text-secondary)}
.tile .v{font-size:26px;font-weight:650;margin-top:4px}
.tile .n{font-size:12px;color:var(--text-secondary);margin-top:2px}
.card{background:var(--surface-1);border:1px solid var(--border);border-radius:12px;padding:16px 16px 8px;margin-bottom:16px}
.card p.d{margin:0 0 8px;color:var(--text-secondary);font-size:13px}
.legend{display:flex;gap:16px;font-size:13px;color:var(--text-secondary);margin:4px 0 4px}
.legend span{display:inline-flex;align-items:center;gap:6px}
.sw{display:inline-block;width:10px;height:10px;border-radius:3px}
svg{width:100%;height:auto;display:block;overflow:visible}
svg text{font-family:inherit}
.grid{stroke:var(--grid);stroke-width:1} .axis{stroke:var(--axis);stroke-width:1}
.tick{fill:var(--text-secondary);font-size:11px;font-variant-numeric:tabular-nums}
.atitle{fill:var(--text-secondary);font-size:12px}
.dlabel{fill:var(--text-primary);font-size:12px;font-weight:600}
.cross{stroke:var(--axis);stroke-width:1}
.ref{stroke:var(--text-secondary);stroke-width:1;stroke-dasharray:4 4}
table{border-collapse:collapse;width:100%;font-size:13px;font-variant-numeric:tabular-nums}
th,td{text-align:right;padding:6px 10px;border-bottom:1px solid var(--grid)}
th:first-child,td:first-child{text-align:left}
th{color:var(--text-secondary);font-weight:500}
details{margin-top:8px;font-size:13px} summary{cursor:pointer;color:var(--text-secondary);padding:6px 0}
#tip{position:fixed;display:none;pointer-events:none;background:var(--surface-1);color:var(--text-primary);
  border:1px solid var(--border);box-shadow:0 4px 16px rgba(0,0,0,.14);border-radius:8px;padding:8px 10px;
  font-size:12px;line-height:1.5;z-index:10;max-width:280px}
#tip .sw{margin-right:6px}
.two{display:grid;grid-template-columns:1fr 1fr;gap:16px} @media (max-width:820px){.two{grid-template-columns:1fr}}
</style></head>
<body><div class="viz-root"><div class="wrap">
<h1>Load test report</h1>
<p class="sub" id="sub"></p>
<div class="verdict" id="verdict"></div>
<div class="tiles" id="tiles"></div>

<div class="card"><h2>Response time per request</h2>
<p class="d">Each dot is one question, placed at the moment it was sent. A flat band means the server kept up; a rising band means a queue was building.</p>
<div class="legend" id="lg-scatter"></div><div id="c-scatter"></div></div>

<div class="card"><h2>Requests per minute: sent vs answered</h2>
<p class="d">Measured in <span id="bk"></span>-second windows and scaled to per minute. If "answered" stays below "sent", the server is falling behind.</p>
<div class="legend" id="lg-rate"></div><div id="c-rate"></div>
<details><summary>Show data table</summary><div id="t-buckets"></div></details></div>

<div class="card"><h2>Output throughput</h2>
<p class="d">Tokens (word pieces) generated per second across all users, including the model's hidden reasoning.</p>
<div id="c-tps"></div></div>

<div class="two">
<div class="card"><h2>Average response time per user</h2><p class="d">Every simulated user should be served equally.</p><div id="c-users"></div></div>
<div class="card"><h2>Per user</h2><div id="t-users"></div><div id="t-errors"></div></div>
</div>
</div></div>
<div id="tip"></div>
<script>
const D=__DATA__, S=D.summary, NS='http://www.w3.org/2000/svg';
function el(t,a,p){const e=document.createElementNS(NS,t);for(const k in a)e.setAttribute(k,a[k]);if(p)p.appendChild(e);return e}
function txt(t,a,p,s){const e=el('text',a,p);e.textContent=s;return e}
const esc=s=>String(s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const mmss=s=>Math.floor(s/60)+':'+String(Math.round(s%60)).padStart(2,'0');
const sec=v=>v==null?'–':(v<10?v.toFixed(1):Math.round(v))+' s';
function niceMax(v){if(v<=0)return 1;const p=Math.pow(10,Math.floor(Math.log10(v)));const n=v/p;return (n<=1?1:n<=2?2:n<=2.5?2.5:n<=5?5:10)*p}
const tip=document.getElementById('tip');
function showTip(h,x,y){tip.innerHTML=h;tip.style.display='block';const r=tip.getBoundingClientRect();
  let L=x+14,T=y+14;if(L+r.width>innerWidth-8)L=x-r.width-14;if(T+r.height>innerHeight-8)T=y-r.height-14;
  tip.style.left=L+'px';tip.style.top=T+'px'}
function hideTip(){tip.style.display='none'}
function svgPt(svg,ev){const p=svg.createSVGPoint();p.x=ev.clientX;p.y=ev.clientY;return p.matrixTransform(svg.getScreenCTM().inverse())}

function frame(host,xMax,yMax,xLab,yLab,yFmt,H){
  const W=720;H=H||260;const m={l:56,r:96,t:14,b:40},pw=W-m.l-m.r,ph=H-m.t-m.b;
  const svg=el('svg',{viewBox:`0 0 ${W} ${H}`,role:'img','aria-label':yLab+' over '+xLab},host);
  const X=v=>m.l+v/xMax*pw,Y=v=>m.t+ph-v/yMax*ph;
  for(let i=0;i<=4;i++){const v=yMax*i/4,y=Y(v);el('line',{x1:m.l,x2:m.l+pw,y1:y,y2:y,class:i?'grid':'axis'},svg);
    txt('text',{x:m.l-8,y:y+4,'text-anchor':'end',class:'tick'},svg,yFmt(v))}
  for(let i=0;i<=5;i++){const v=xMax*i/5;txt('text',{x:X(v),y:m.t+ph+18,'text-anchor':'middle',class:'tick'},svg,mmss(v))}
  txt('text',{x:m.l+pw/2,y:H-4,'text-anchor':'middle',class:'atitle'},svg,xLab);
  txt('text',{x:14,y:m.t+ph/2,'text-anchor':'middle',class:'atitle',transform:`rotate(-90 14 ${m.t+ph/2})`},svg,yLab);
  return {svg,X,Y,m,pw,ph}}

function legend(id,items){document.getElementById(id).innerHTML=items.map(([n,c,shape])=>
  `<span>${shape==='x'?'<b style="color:var('+c+')">✕</b>':'<i class="sw" style="background:var('+c+')"></i>'}${n}</span>`).join('')}

function scatter(){
  const R=D.requests,xMax=S.duration_s,yMax=niceMax(Math.max(1,...R.map(r=>r.latency))*1.05);
  const f=frame(document.getElementById('c-scatter'),xMax,yMax,'Time since test start (m:ss)','Response time (s)',v=>Math.round(v*10)/10);
  const items=[['Answered','--series-1']];if(S.failed)items.push(['Failed','--critical','x']);legend('lg-scatter',items);
  if(S.lat_p95!=null){const y=f.Y(S.lat_p95);el('line',{x1:f.m.l,x2:f.m.l+f.pw,y1:y,y2:y,class:'ref'},f.svg);
    txt('text',{x:f.m.l+f.pw+8,y:y+4,class:'dlabel'},f.svg,'95%: '+sec(S.lat_p95))}
  R.forEach(r=>{const cx=f.X(r.start),cy=f.Y(r.latency),g=el('g',{},f.svg);
    if(r.ok)el('circle',{cx,cy,r:4,fill:'var(--series-1)',stroke:'var(--surface-1)','stroke-width':1.5},g);
    else el('path',{d:`M${cx-4} ${cy-4}L${cx+4} ${cy+4}M${cx-4} ${cy+4}L${cx+4} ${cy-4}`,stroke:'var(--critical)','stroke-width':2},g);
    const h=el('circle',{cx,cy,r:8,fill:'transparent'},g);
    h.addEventListener('mousemove',ev=>showTip(`<b>${esc(r.user)}</b> · sent at ${mmss(r.start)}<div>Response time: <b>${sec(r.latency)}</b></div><div>First token after: <b>${r.ttft==null?'–':r.ttft.toFixed(2)+' s'}</b></div><div>Output tokens: <b>${r.tokens}</b></div>${r.ok?'':'<div>⚠ Failed: '+esc(r.error)+'</div>'}`,ev.clientX,ev.clientY));
    h.addEventListener('mouseleave',hideTip)})}

function lines(id,series,yLab,yFmt,lgId){
  const B=D.buckets,xMax=S.duration_s,yMax=niceMax(Math.max(1,...series.flatMap(s=>B.map(b=>b[s.k])))*1.08);
  const f=frame(document.getElementById(id),xMax,yMax,'Time since test start (m:ss)',yLab,yFmt);
  if(lgId)legend(lgId,series.map(s=>[s.name,s.c]));
  const ends=[];
  series.forEach(s=>{const d=B.map((b,j)=>(j?'L':'M')+f.X(b.t).toFixed(1)+' '+f.Y(b[s.k]).toFixed(1)).join(' ');
    el('path',{d,fill:'none',stroke:`var(${s.c})`,'stroke-width':2,'stroke-linejoin':'round','stroke-linecap':'round'},f.svg);
    const lb=B[B.length-1];ends.push({s,x:f.X(lb.t)+8,y:f.Y(lb[s.k])+4})});
  if(series.length>1){ends.sort((a,b)=>a.y-b.y);for(let i=1;i<ends.length;i++)if(ends[i].y-ends[i-1].y<14)ends[i].y=ends[i-1].y+14;
    ends.forEach(e=>txt('text',{x:e.x,y:e.y,class:'dlabel'},f.svg,e.s.name))}
  const cross=el('line',{y1:f.m.t,y2:f.m.t+f.ph,class:'cross',visibility:'hidden'},f.svg);
  const dots=series.map(s=>el('circle',{r:4,fill:`var(${s.c})`,stroke:'var(--surface-1)','stroke-width':2,visibility:'hidden'},f.svg));
  const hit=el('rect',{x:f.m.l,y:f.m.t,width:f.pw,height:f.ph,fill:'transparent'},f.svg);
  hit.addEventListener('mousemove',ev=>{const p=svgPt(f.svg,ev);let k=0,best=1e9;
    B.forEach((b,j)=>{const d=Math.abs(f.X(b.t)-p.x);if(d<best){best=d;k=j}});const b=B[k],h=D.bucket_s/2;
    cross.setAttribute('x1',f.X(b.t));cross.setAttribute('x2',f.X(b.t));cross.setAttribute('visibility','visible');
    let html=`<b>${mmss(b.t-h)}–${mmss(b.t+h)}</b>`;
    series.forEach((s,i)=>{dots[i].setAttribute('cx',f.X(b.t));dots[i].setAttribute('cy',f.Y(b[s.k]));dots[i].setAttribute('visibility','visible');
      html+=`<div><i class="sw" style="background:var(${s.c})"></i>${s.name}: <b>${yFmt(b[s.k])}</b></div>`});
    showTip(html,ev.clientX,ev.clientY)});
  hit.addEventListener('mouseleave',()=>{cross.setAttribute('visibility','hidden');dots.forEach(d=>d.setAttribute('visibility','hidden'));hideTip()})}

function barPath(x,y,w,h,r){r=Math.min(r,h,w/2);return `M${x} ${y+h}V${y+r}Q${x} ${y} ${x+r} ${y}H${x+w-r}Q${x+w} ${y} ${x+w} ${y+r}V${y+h}Z`}
function userBars(){
  const U=D.users,W=480,H=260,m={l:48,r:12,t:22,b:36},pw=W-m.l-m.r,ph=H-m.t-m.b;
  const svg=el('svg',{viewBox:`0 0 ${W} ${H}`,role:'img','aria-label':'Average response time per user'},document.getElementById('c-users'));
  const yMax=niceMax(Math.max(1,...U.map(u=>u.avg))*1.12),Y=v=>m.t+ph-v/yMax*ph;
  for(let i=0;i<=4;i++){const v=yMax*i/4,y=Y(v);el('line',{x1:m.l,x2:m.l+pw,y1:y,y2:y,class:i?'grid':'axis'},svg);
    txt('text',{x:m.l-8,y:y+4,'text-anchor':'end',class:'tick'},svg,Math.round(v*10)/10)}
  txt('text',{x:12,y:m.t+ph/2,'text-anchor':'middle',class:'atitle',transform:`rotate(-90 12 ${m.t+ph/2})`},svg,'Seconds');
  const band=pw/U.length,bw=Math.min(48,band*0.56);
  U.forEach((u,i)=>{const x=m.l+band*i+(band-bw)/2,y=Y(u.avg);
    el('path',{d:barPath(x,y,bw,m.t+ph-y,4),fill:'var(--series-1)'},svg);
    txt('text',{x:x+bw/2,y:y-6,'text-anchor':'middle',class:'dlabel'},svg,sec(u.avg));
    txt('text',{x:x+bw/2,y:m.t+ph+18,'text-anchor':'middle',class:'tick'},svg,u.user.replace('loadtest-',''));
    const h=el('rect',{x:m.l+band*i,y:m.t,width:band,height:ph,fill:'transparent'},svg);
    h.addEventListener('mousemove',ev=>showTip(`<b>${esc(u.user)}</b><div>Requests: <b>${u.ok} / ${u.requests}</b> answered</div><div>Average: <b>${sec(u.avg)}</b></div><div>95% within: <b>${sec(u.p95)}</b></div><div>Output tokens: <b>${u.tokens.toLocaleString()}</b></div>`,ev.clientX,ev.clientY));
    h.addEventListener('mouseleave',hideTip)})}

function table(id,head,rows){document.getElementById(id).innerHTML='<table><tr>'+head.map(h=>'<th>'+h+'</th>').join('')+'</tr>'+
  rows.map(r=>'<tr>'+r.map(c=>'<td>'+c+'</td>').join('')+'</tr>').join('')+'</table>'}

document.getElementById('sub').textContent=`${S.started} · ${S.users} simulated users · target ${S.target_rpm} requests/min for ${S.minutes} min · up to ${S.max_tokens} tokens per answer · ${S.base}`;
const icon={good:'✓',warning:'!',critical:'✕'}[S.verdict_level];
const vd=document.getElementById('verdict');vd.className='verdict '+S.verdict_level;vd.innerHTML=`<span class="ic">${icon}</span><div>${esc(S.verdict)}</div>`;
const tiles=[['Requests answered',`${S.ok} / ${S.sent}`,`${S.success_rate.toFixed(1)}% success`],
  ['Answered per minute',Math.round(S.achieved_rpm),`target ${S.target_rpm}`],
  ['Median response time',sec(S.lat_p50),'half of answers were faster'],
  ['95% answered within',sec(S.lat_p95),`slowest ${sec(S.lat_max)}`],
  ['First token after',sec(S.ttft_p50),'median wait before text starts'],
  ['Output speed',Math.round(S.throughput_tps)+' tok/s',`all users combined · ${S.per_request_tps_p50==null?'–':Math.round(S.per_request_tps_p50)} tok/s per answer`]];
document.getElementById('tiles').innerHTML=tiles.map(t=>`<div class="tile"><div class="k">${t[0]}</div><div class="v">${t[1]}</div><div class="n">${t[2]}</div></div>`).join('');
document.getElementById('bk').textContent=D.bucket_s;
scatter();
lines('c-rate',[{k:'sent_rpm',name:'Sent',c:'--series-2'},{k:'done_rpm',name:'Answered',c:'--series-1'}],'Requests per minute',v=>Math.round(v),'lg-rate');
lines('c-tps',[{k:'tps',name:'Tokens/s',c:'--series-1'}],'Output tokens per second',v=>Math.round(v));
userBars();
table('t-users',['User','Answered','Average','95% within','Tokens'],D.users.map(u=>[esc(u.user.replace('loadtest-','')),u.ok+' / '+u.requests,sec(u.avg),sec(u.p95),u.tokens.toLocaleString()]));
if(D.errors.length){document.getElementById('t-errors').innerHTML='<h2 style="margin-top:16px">Errors</h2>';
  const d=document.createElement('div');d.id='t-err';document.getElementById('t-errors').appendChild(d);
  table('t-err',['Error','Count'],D.errors.map(e=>[esc(e[0]),e[1]]))}
table('t-buckets',['Window','Sent/min','Answered/min','Tokens/s'],D.buckets.map(b=>[mmss(b.t-D.bucket_s/2)+'–'+mmss(b.t+D.bucket_s/2),Math.round(b.sent_rpm),Math.round(b.done_rpm),Math.round(b.tps)]));
</script></body></html>
"""

if __name__ == "__main__":
    main()
