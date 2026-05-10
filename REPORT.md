# gonkascan API Benchmark — Qwen3-235B-A22B-Instruct-2507-FP8

**Date**: 2026-05-10
**Target**: https://api.gonkascan.com (production gateway)
**Model**: Qwen/Qwen3-235B-A22B-Instruct-2507-FP8
**Reporter**: <YOUR NAME>

## TL;DR

- Peak observed throughput: **336.9 tok/s output** (sharegpt c=32, 123/200 successful requests)
- Initial unprotected benchmark run (~640 reqs / 30 min) crashed the upstream backend, validating that gateway rate limiting is essential
- After rate limiting was added, success rates are stable at low concurrency but **degrade non-monotonically at higher concurrencies** (random c=32: 19% success; sharegpt c=64: 4% success)
- Rate limiting is implemented at the **TLS layer (connection reset during handshake) rather than HTTP 429**, breaking standard client retry logic — there is no Retry-After header, no X-RateLimit-* hints
- TPOT and ITL metrics are distorted by Cloudflare/Caddy ~100ms SSE proxy buffering — only TTFT and aggregate output throughput are reliable

## API Under Test

| Property | Value |
|---|---|
| Endpoint | POST https://api.gonkascan.com/v1/chat/completions |
| Model ID | Qwen/Qwen3-235B-A22B-Instruct-2507-FP8 |
| Auth | Bearer token (API key) |
| Protocol | HTTPS (HTTP/2), OpenAI-compatible |
| Streaming | Supported (text/event-stream) |
| Observed stack | Cloudflare (cf-ray header) -> Caddy 1.1 (via header) -> upstream LLM backend |
| Backend hint | Response IDs use devshard-NNN-NNNN pattern, suggesting multiple backend shards |

## Methodology

- Tool: vLLM benchmark_serving.py from vllm/vllm-openai:v0.10.0 image
- Backend: openai-chat against /v1/chat/completions
- Concurrency grid: 1, 4, 16, 32, 64
- Datasets:
  - random: 1024 input tokens / 256 output tokens, fixed length
  - sharegpt: ShareGPT_V3 conversations, 256 max output tokens
- Per-run prompts: 30 / 80 / 200 / 200 / 200 (by concurrency)
- Warm-up: 30-prompt random c=4 run, results discarded
- Seed: 42 (all runs)
- Patch needed: gateway rejects multimodal-array form of messages.content; patched backend_request_func.py to send plain-string content

The patched client and matrix runner with retry logic are at scripts/patched/backend_request_func.py and scripts/run_matrix_gateway_v2.sh.

## Story: An unintended capacity test

Phase C had to be run twice. The first run revealed a critical operational gap.

### First run (without upstream rate limiting)

The benchmark client started the matrix at low concurrency. Initial runs (c=1, c=4, c=16) succeeded normally. But after approximately 640 cumulative requests over 30 minutes, the upstream backend started returning sustained HTTP 502 Bad Gateway responses. By the time the matrix reached sharegpt c=1, only 3 out of 30 requests succeeded (90% failure). The script then died on a transient 502 in the next run's "initial test run" probe.

The benchmark unintentionally became a capacity test: under sustained moderate load, the gateway-to-upstream path overwhelms upstream without backpressure.

### Second run (after rate limiting added)

After the operations team enabled rate limiting on the upstream, the matrix was re-run with retry logic added to handle transient errors. This is the data reported below.

## Results

dataset    conc    n   ok  success%  req/s  out_tps  ttft_med  ttft_p99  tpot_med*
random        1   30   28      93%   0.05    18.9      6681     66947      24.6
random        4   80   78      98%   0.11    41.5     17185    103611      22.8
random       16  200  169      85%   0.29    98.6     19351    118472      15.3
random       32  200   38      19%   0.28    89.3     35877     92514     183.5
random       64  200  200     100%   0.88   300.5     38565     93110      21.3
sharegpt      1   30   30     100%   0.02    21.8     23387    116125      14.0
sharegpt      4   80   38      48%   0.07    71.6     31460     70043      13.5
sharegpt     16  200  143      72%   0.21   199.3     54322    109305      13.7
sharegpt     32  200  123      62%   0.35   336.9     60944    124689      14.1
sharegpt     64  200    8       4%   0.15   148.7     26714     51432      14.9

* tpot_med distorted by proxy SSE batching; see Finding 5

Columns:
- ok / success%: requests that returned successfully out of n total
- req/s: completed requests per second (wall-clock)
- out_tps: output token throughput across all successful requests
- ttft_med / ttft_p99: median and 99th percentile time-to-first-token in ms
- tpot_med: median time-per-output-token in ms (NOT comparable across phases due to proxy buffering)

## Error analysis

All Phase C v2 failures (~600 across the matrix) returned the same error class:

    aiohttp.client_exceptions.ClientConnectorError:
      Cannot connect to host api.gonkascan.com:443 ssl:default [None]
    Caused by: ConnectionResetError during SSL handshake

This is not an HTTP-level error. The gateway accepts TCP connection then resets during TLS handshake. There is no HTTP status code returned, no Retry-After header, no rate-limit hint of any kind.

## Findings

### Finding 1: An unprotected production gateway can be accidentally DoS'd

Phase C v1 (~640 cumulative requests over 30 minutes at moderate concurrency) crashed the upstream backend. This was not an attack — it was a routine benchmark with concurrency capped at 64. Any production LLM API gateway must enforce upstream rate limiting; without it, a single misbehaving client can degrade service for all users.

### Finding 2: Rate limit is non-monotonic across concurrency

After rate limiting was enabled, success rates at low concurrency are stable (c=1, c=4: 93-100%) but degrade sharply at specific points (random c=32: 19%; sharegpt c=64: 4%). The pattern is not "more concurrency = more failures": random c=64 was 100% successful while c=32 was only 19%. This suggests a burst-bucket or sliding-window rate limiter where cumulative request count over a window matters more than instantaneous concurrency, with cumulative load building up over the course of the matrix run.

### Finding 3: Rate limiting at TLS layer breaks standard client retry

All ~600 failed requests returned aiohttp.ClientConnectorError caused by ConnectionResetError during TLS handshake. The gateway did not return HTTP 429 or any other recognizable status code. Implications:

- Standard backoff libraries (e.g., openai-python's auto-retry) cannot identify this as a throttle vs network outage
- No Retry-After header means clients cannot know when to retry
- No X-RateLimit-* hints means clients cannot self-throttle preventatively
- Errors look like network failures in monitoring/dashboards, masking the real cause

Recommendation: replace TLS-reset with HTTP 429 + Retry-After + X-RateLimit-Limit / -Remaining / -Reset headers per RFC 6585.

### Finding 4: When successful, throughput is competitive with H100-class hardware

Peak output throughput: 336.9 tok/s on sharegpt c=32 (123 successful requests). At single-request concurrency the gateway delivers 18.9-21.8 tok/s.

For reference, a 235B-A22B FP8 MoE model on 8x RTX 4090 PCIe (no NVLink) typically tops out at ~25 tok/s per single request even with full software optimization (CUDA Graph + FlashInfer + tuned kernels). The gateway matches or exceeds this at low concurrency and significantly exceeds at peak, suggesting the upstream backend runs on H100/H200 NVLink-class hardware.

### Finding 5: Streaming TPOT/ITL metrics are distorted by proxy buffering

Phase C tpot_med ranges 13-25 ms across most concurrencies. This is physically impossible if it represented real per-token decode latency on a 235B-A22B MoE model.

Manual SSE timestamp inspection at c=1 showed tokens arrive in micro-bursts of approximately 9 chunks every 100 ms. This is consistent with Cloudflare/Caddy buffering streamed SSE in 100 ms windows. Within a burst, ITL approaches 0; between bursts, ITL jumps to ~100 ms. The benchmark's median ITL/TPOT calculation picks the within-burst values, which is artificially low.

Implication: TPOT and ITL are not reliable metrics for end-to-end gateway behavior. Only TTFT (which captures the full queueing delay) and aggregate output throughput are meaningful.

## Asks for the gateway operations team

1. **Replace TLS-reset rate limiting with HTTP 429 + Retry-After**: per RFC 6585. This is the single highest-impact change — it allows clients to implement standard backoff libraries instead of seeing throttle as network outage.

2. **Investigate the non-monotonic failure pattern**: random c=32 failing at 19% while c=64 succeeds at 100% is unusual. Determine whether this is per-shard limit, global burst limit, or upstream queueing artifact. Consider exposing the rate limit shape in documentation.

3. **Surface rate-limit hints**: X-RateLimit-Limit / -Remaining / -Reset headers on successful responses allow well-behaved clients to self-throttle before hitting the limit. This reduces failed-request cost on both sides.

## Reproduction

Build the benchmark client image (Dockerfile is in scripts/):

    cd scripts && docker build -t vllm-bench-client:v0.10.0 -f Dockerfile.bench .

Set API key as environment variable (do not paste in command line):

    read -s -p "Paste API key: " GONKA_API_KEY && echo
    export GONKA_API_KEY

Run the matrix:

    bash scripts/run_matrix_gateway_v2.sh

Aggregate results:

    python3 scripts/aggregate_v2.py

Total wall-clock for the matrix run: ~85 minutes including retries, on a rate-limited gateway.

Raw JSON results in results/phaseC-gateway/. Per-run client logs in logs/C_gateway/.
