# gonkascan API Benchmark — Qwen3-235B-A22B-FP8

Production benchmark of the gonkascan API gateway (https://api.gonkascan.com), serving Qwen/Qwen3-235B-A22B-Instruct-2507-FP8.

## TL;DR

- Peak throughput: **336.9 tok/s output** at sharegpt c=32 (with 62% success rate at that concurrency)
- Single-request: ~21 tok/s, suggesting backend on H100/H200 NVLink-class hardware
- Rate limit is enforced at TLS layer (connection reset) instead of HTTP 429 — breaks standard client retry
- Initial unprotected benchmark accidentally crashed the upstream after ~640 requests, validating the need for gateway-level rate limiting

See [REPORT.md](REPORT.md) for full methodology, results, error analysis, findings, and asks for the operations team.

## Contents

- **[REPORT.md](REPORT.md)** — Full benchmark report
- **[results/phaseC-gateway/](results/phaseC-gateway/)** — Raw JSON output from `benchmark_serving.py` (10 runs across concurrency 1/4/16/32/64 × random/sharegpt)
- **[logs/](logs/)** — Per-run benchmark client logs and aggregate output
- **[scripts/](scripts/)** — Matrix runner, aggregator, Dockerfile, and required client patch

## Quick reproduction

Build the client image:

    cd scripts && docker build -t vllm-bench-client:v0.10.0 -f Dockerfile.bench .

Set API key (input is hidden):

    read -s -p "Paste API key: " GONKA_API_KEY && echo
    export GONKA_API_KEY

Run the matrix (~85 minutes including retries):

    bash scripts/run_matrix_gateway_v2.sh

Aggregate results:

    python3 scripts/aggregate_v2.py

## Concurrency grid

| Concurrency | Random prompts | ShareGPT prompts |
|---|---|---|
| 1 | 30 | 30 |
| 4 | 80 | 80 |
| 16 | 200 | 200 |
| 32 | 200 | 200 |
| 64 | 200 | 200 |

## Required patch

The gateway rejects multimodal-array form of `messages.content` (returns HTTP 422). The benchmark tool's default sends multimodal-array; [scripts/patched/backend_request_func.py](scripts/patched/backend_request_func.py) sends plain-string instead. The runner mounts this file into the benchmark container automatically.

## Tool

vLLM benchmark_serving.py from `vllm/vllm-openai:v0.10.0` Docker image, against the OpenAI-compatible `/v1/chat/completions` endpoint.

Backend stack observed in response headers: Cloudflare (cf-ray) → Caddy (via 1.1) → upstream LLM serving cluster.

---

## Phase D Update (2026-05-11): After ops rate-limit improvements

After Phase C feedback, the gateway operations team adjusted rate limiting. Re-running the benchmark showed dramatic improvements at low concurrency and a different (mostly improved, partly worse) failure mode at high concurrency.

**Highlights:**
- TTFT median **3-16x faster** at low concurrency (e.g., sharegpt c=4: 31.5s -> 2.0s)
- Output throughput **roughly doubled** at every measured low-concurrency point
- Error mode changed from TLS-handshake reset to **HTTP 503** (partial fix to Finding C-3)
- New trade-off: cumulative per-key quota window now prevents single-key matrix benchmarks at c >= 16

See [REPORT.md](REPORT.md) "Addendum — Phase D" section for full data, updated findings, and 6 asks (3 still open from C, 3 new from D).

**Phase D data:** [results/phaseD-gateway/](results/phaseD-gateway/) (5 clean runs + 2 partial + 4 absent runs documented in REPORT)

---

## Phase E Update (2026-05-13): Connection-reuse fix + node4 nginx 503 fix

After Phase D feedback, ops fixed an nginx 503 misconfiguration on node4.gonka.ai AND hinted the benchmark client should reuse connections (which it didn't by default). Both addressed before re-running.

**Headline:**
- Mini-smoke (50 prompts c=4): **63.5 → 135.4 tok/s (2.1× throughput)**, TTFT P99 73s → 2.5s (**29× tighter**), success rate 47/50 → **50/50**
- Matrix c=4 random: throughput **1.84× faster**, success 100%
- Rate-limit error mix shifted from 503-dominant (Phase D) to **429-dominant** (Phase E)
- **New finding (E-3):** at c=16, pooled connections see `ConnectionResetError` mid-stream — server actively closes keep-alive connections when rate-limit trips (rather than emitting 429 on the live connection)
- **Cumulative per-key quota** still prevents single-key matrix benchmarks at c ≥ 16 (same as Phase D)

See [REPORT.md](REPORT.md) "Addendum — Phase E" for full data, comparison with Phase D, 4 findings, and 9 asks (6 from C/D + 3 new from E).

**Phase E data:** [results/phaseE-gateway/](results/phaseE-gateway/) (5 clean + 3 partial + 3 absent runs documented in REPORT)

**Bonus finding (E-1):** The default vLLM `benchmark_serving.py` does NOT reuse connections (creates a fresh `aiohttp.ClientSession` per request → fresh TCP+TLS handshake every call). On rate-limited HTTPS endpoints this can hide ~2× of the API's real performance behind client-side overhead. The fix is a small upstream-friendly patch — see [scripts/patched/backend_request_func.py](scripts/patched/backend_request_func.py).
