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

---

# Addendum — Phase D: After ops rate-limit improvements (2026-05-11)

## Background

Following Phase C v2's findings (especially Finding 3: TLS-layer rate limiting), the gateway operations team made adjustments. We re-ran the benchmark to verify what improved.

## Methodology

- Same benchmark tool (vLLM v0.10.0 benchmark_serving.py), same patched client, same concurrency grid (1, 4, 16, 32, 64), same datasets (random, sharegpt), same seed (42)
- New API key issued by ops after rate-limit reconfiguration
- Same machine, same time-of-day window, same backend (api.gonkascan.com)

## Results

dataset    conc    n   ok  success%  out_tps  ttft_med  ttft_p99  tpot_med*
random        1   30   29      97%    35.6     1996     ----      23.8
random        4   80   80     100%    70.0     2273     ----      22.9
sharegpt      1   30   30     100%    36.1     1984     2576      23.1
sharegpt      4   80   79      99%   137.7     1994     3339      23.2
random       16  200   21      10%   148.8     2575     ----      22.8  (rate-limit cut)
sharegpt     32  200   10       5%    75.3     2378     ----      23.1  (rate-limit cut)
random       32  200    -       -       -        -         -         -    (full failure, HTTP 503)
random       64  200    -       -       -        -         -         -    (full failure, HTTP 503)
sharegpt     16  200    -       -       -        -         -         -    (full failure, HTTP 503)
sharegpt     64  200    -       -       -        -         -         -    (full failure, HTTP 503)

* tpot_med still distorted by proxy SSE batching; see Phase C Finding 5
"rate-limit cut" = run started but cumulative quota window cut off most requests partway through (only 5-10% completed)
"full failure" = initial test run returned HTTP 503 Service Unavailable, all 3 retry attempts failed

## Comparison — Phase C v2 vs Phase D (matched concurrency points)

run            metric         C_v2        D         change
random  c=1   out_tps         18.9      35.6      1.88x faster
random  c=1   ttft_med       6681      1996      3.3x faster
random  c=4   out_tps         41.5      70.0      1.69x faster
random  c=4   ttft_med      17185      2273      7.6x faster
sharegpt c=1  out_tps         21.8      36.1      1.66x faster
sharegpt c=1  ttft_med      23387      1984      11.8x faster
sharegpt c=4  out_tps         71.6     137.7      1.92x faster
sharegpt c=4  ttft_med      31460      1994      15.8x faster

## Phase D Findings

### Finding D-1: Error class moved from TLS-reset to mix of HTTP 503 + HTTP 429 — bigger fix than initially observed

Phase C v2 reported that rate limiting was enforced by resetting the TLS handshake. After ops adjustments, the rate-limit signal is now an HTTP response with a real status code.

Initial inspection suggested all failures were HTTP 503, but a closer look at the per-request errors stored inside partial runs revealed a more nuanced picture — two failure paths return different status codes:

| Failure path | HTTP 503 | HTTP 429 |
|---|---|---|
| Initial-probe failure (script-aborting) | 100% (20 / 20) | 0% |
| Mid-run per-request failure (random c=16, 179 errors) | 60% (107) | 40% (72) |
| Mid-run per-request failure (sharegpt c=32, 190 errors) | 53% (100) | 47% (90) |

So the rate limiter does return HTTP 429 "Too Many Requests" for ~44% of mid-run failures — but is mixed with HTTP 503 "Service Unavailable" for the rest. The initial-probe path is 100% 503.

Progression across rounds:

- Phase C v2 (before): `aiohttp.ClientConnectorError` / `ConnectionResetError` during SSL handshake. No HTTP code at all.
- Phase D (after): Mix of HTTP 503 and HTTP 429, depending on failure path. Standard HTTP-aware retry libraries can now classify the error.

Still missing:
- HTTP 429 vs 503 inconsistency — clients cannot rely on either code alone, and the semantics are different (429 = client should throttle; 503 = server problem, retry the same request)
- No `Retry-After` header on either response
- No `X-RateLimit-*` headers — clients still cannot self-throttle preventatively

### Finding D-2: Low-concurrency end-user experience dramatically improved

At single-request and c=4 concurrency, TTFT median dropped 3-16x across both datasets (e.g., sharegpt c=4: 31.5s -> 2.0s). Output throughput roughly doubled at every measured low-concurrency point. Success rates at c=1 and c=4 went from 93-98% to 97-100%.

This indicates the rate limit changes did not just gate requests — they also reduced internal queueing for requests that pass through. This is a clear win for typical interactive end-user traffic.

### Finding D-3: Cumulative quota window now prevents single-key matrix benchmarks

In Phase C v2, matrix runs at all 5 concurrency levels could complete (with varying success rates). In Phase D, after roughly 200 successful requests, the gateway begins returning HTTP 503 on any subsequent run and continues for several minutes. The pattern is consistent with a sliding-window rate limit (per-key, ~200 requests per ~5-15 minute window, exact parameters undocumented).

Practical impact:
- Improves: multi-tenant fairness — no single user can monopolize the backend for an extended period
- Breaks: single-key load testing — matrix benchmarks at c >= 16 with N=200 cannot complete in a single window
- Workaround: tested clients must throttle, or split into multiple smaller windows with cool-down between

In our retry, two of the original 200-prompt runs cut off after only 10-21 successful prompts (recorded in `*_PARTIAL_*.json` files for transparency). Four more runs failed entirely on the initial-test probe and never produced any data.

### Finding D-4: TTFT P99 is now bounded; was unbounded in Phase C v2

Phase C v2 had TTFT P99 in the 70-130 second range due to deep request queueing inside the gateway. Phase D's clean low-concurrency runs have TTFT P99 of 2.5-3.3 seconds — roughly 30x tighter. This suggests the gateway now drops requests sooner (via HTTP 503) rather than letting them sit in a long queue.

## Updated asks for the gateway operations team

| Original ask | Status after Phase D |
|---|---|
| 1. Replace TLS-reset rate limiting with HTTP 429 + Retry-After | Partially addressed: rate limiter returns 429 for ~44% of mid-run failures, but mixed with 503 for the rest. No Retry-After header. |
| 2. Investigate non-monotonic failure pattern | Different pattern now — cumulative-window quota. Trade-off explained but not documented |
| 3. Surface rate-limit hints via X-RateLimit-* headers | Not addressed: still no rate-limit metadata in response headers |

Three new asks based on Phase D:

### Ask 4 (refinement of Ask 1): Make rate-limit responses consistently HTTP 429

Currently rate-limit failures return a mix: HTTP 429 for ~44% of mid-run per-request errors, HTTP 503 for the other ~56%, and HTTP 503 for 100% of initial-probe failures. This inconsistency means clients cannot rely on either code:

- 429 and 503 have different recommended client behaviors (429 = throttle future requests; 503 = retry this request with backoff)
- The semantic split between "rate limited" and "server error" gets lost
- Some retry libraries will retry on 503 but not 429, or vice versa, leading to inconsistent client behavior

The likely cause is a proxy/load-balancer layer (Caddy or Cloudflare) sometimes converting 429 to 503 when the limiter is itself under load. Pinning this down and emitting 429 consistently (per RFC 6585) would let clients reuse existing SDK logic — OpenAI and Anthropic both use 429.

### Ask 5: Add a `Retry-After` header to the 503 response

Even keeping 503, adding `Retry-After: <seconds>` gives clients a concrete recovery time. Standard HTTP retry libraries already honor this header.

### Ask 6: Document the rate limit parameters in API docs

Phase D's quota appears to be roughly 200 requests per ~5-15 minute sliding window per API key, but this is inferred from observation. Documenting the actual numbers (and giving clients `X-RateLimit-Limit` / `-Remaining` / `-Reset` headers) lets clients build correctly without trial-and-error.

## Reproduction (Phase D)

Same scripts as Phase C v2 (`scripts/run_matrix_gateway_v2.sh` with PHASE=D_gateway). The matrix runner accepts any phase name.

For the partial retry of just-failed runs at lower concurrency: see `scripts/retry_phaseD_failed.sh` (template that takes 60-second pauses between runs and stops after 2 consecutive failures).

Raw JSON results in `results/phaseD-gateway/`. Files suffixed `_PARTIAL_NNpct.json` indicate runs that started but were cut by the cumulative quota; the headline success metrics in those files are NOT representative of API performance.

---

# Addendum — Phase E: After connection-reuse fix + node4 nginx 503 fix (2026-05-13)

## Background

Following Phase D, ops provided two improvements:
1. Fixed a 503 nginx rate limit on node4.gonka.ai
2. Pointed out that the benchmark client was opening a fresh TCP/TLS connection per request — no connection pooling

Both addressed before Phase E.

## Methodology change

The client (vLLM's `benchmark_serving.py` via `backend_request_func.py`) by default does:

    async with aiohttp.ClientSession(trust_env=True, timeout=...) as session:
        ...

…inside each request handler, creating a fresh session (and thus fresh TCP+TLS connection) per call.

Patch applied: module-level shared `aiohttp.TCPConnector` (limit=512, keepalive_timeout=60, force_close=False) injected into all 6 backend request handlers (`openai`, `openai-chat`, `tgi`, etc.) with `connector_owner=False` so the connector persists across sessions. See `scripts/patched/backend_request_func.py`.

This is a generally-useful upstream patch — any test against an API that uses connection-level rate limiting or counts new TLS handshakes will benefit.

## Results

dataset    conc    n   ok  success%  out_tps  ttft_med  ttft_p99
random        1   30   30     100%    32.5     1948     -
random        4   80   80     100%   128.7     1899     -
sharegpt      1   30   30     100%    35.6     1800     2507
sharegpt      4   80   80     100%   137.3     1804     2353
mini (c=4)   50   50  100%   135.4     1919     2514     (warm-up, kept for D vs E comparison)

random       16  200   56      28%   109.5     3604      -    (rate-limit cut)
random       32  200   11       6%   256.3     2429      -    (rate-limit cut)
sharegpt     64  200   10       5%   296.8     2211      -    (rate-limit cut)

random       64  200    -       -       -        -       -    (full failure, HTTP 503 on initial probe)
sharegpt     16  200    -       -       -        -       -    (full failure)
sharegpt     32  200    -       -       -        -       -    (full failure)

## Comparison — Phase D vs Phase E (matched concurrency points)

run               metric          D         E         change
random  c=1       out_tps        35.6      32.5      ~flat (low concurrency was already saturated by single-stream decode rate)
random  c=1       ttft_med       1996      1948      ~flat
random  c=4       out_tps        70.0     128.7      1.84x faster
random  c=4       ttft_med       2273      1899      1.20x faster
sharegpt c=1      out_tps        36.1      35.6      ~flat
sharegpt c=1      ttft_med       1984      1800      1.10x faster
sharegpt c=4      out_tps       137.7     137.3      ~flat (already saturated D side)
sharegpt c=4      ttft_med       1994      1804      1.11x faster
mini    c=4       out_tps        63.5     135.4      2.13x faster
mini    c=4       ttft_med      10128      1919      5.28x faster
mini    c=4       ttft_p99      73056      2514      29x tighter
mini    c=4       success       47/50     50/50     100% completion

The mini-smoke comparison (same params in both rounds, same time-of-day window) is the cleanest before/after of the connection-reuse change: it captures the entry condition where TLS handshake overhead dominates per-request cost, and shows ~2x throughput / 5x faster TTFT / 29x tighter P99 once connections are pooled.

The matrix c=4 random run shows a smaller but still significant gain (1.84x throughput, 1.20x faster TTFT). Differences from the mini gain are explained by request-time mix and small-N noise.

## Phase E Findings

### Finding E-1: Client-side connection pooling delivers ~2x throughput and 5-30x lower TTFT

The default vLLM benchmark_serving.py opens a new TCP+TLS connection per request. On https endpoints with rate limiting, this hurts twice: (1) per-request TLS handshake adds ~100-300ms RTT, and (2) some rate limiters track new-connection rate alongside request rate, so non-pooled clients amplify their footprint.

Patching the client to share a single TCPConnector across all sessions removed both effects:

- mini-smoke (50 prompts c=4): 63.5 -> 135.4 tok/s (2.13x), TTFT median 10128 -> 1919 ms (5.3x), TTFT P99 73056 -> 2514 ms (29x), success 47/50 -> 50/50.
- matrix random c=4: 70.0 -> 128.7 tok/s (1.84x).

Recommendation for anyone benchmarking remote LLM APIs: do NOT use benchmark_serving.py out of the box against a https endpoint. Patch the connector first. (Filing this upstream to vllm is on our list.)

### Finding E-2: Rate-limit error mix shifted from 503-dominant to 429-dominant

After ops' node4 nginx 503 fix, per-request errors at high concurrency now show:

- random c=32 (partial, 189 errors): 503 = 70 (37%) | 429 = 92 (49%) | other = 27 (14%)
- sharegpt c=64 (partial, 190 errors): 503 = 16 (8%) | 429 = 97 (51%) | other = 77 (41%)

Compare to Phase D, where the mix was roughly 56% / 44% in favor of 503. In Phase E, 429 has become the majority. This is the expected behavior: the rate limiter emits 429, only Caddy/nginx fronting layers occasionally surface 503.

Finding C-3 / D-1 (asks 1, 4) are now more closely fulfilled but not yet uniform.

### Finding E-3: New failure mode at c=16 — connection reset on long-lived keep-alive connections

With per-request connections (Phase D), rate-limit failures present as fresh-connection rejections or HTTP-layer 503/429.

With pooled connections (Phase E), at c=16 random we observed a new pattern:

- 135 of 144 errors were `ConnectionResetError` on the kept-alive connections
- Only 9 surfaced as HTTP 503
- 0 were 429

Interpretation: when the rate limiter trips, the server appears to actively close the kept-alive TCP connection rather than emit a 429 response on that connection. This forces the client to reconnect, where it then hits the rate-limit response. It is a server-side connection-management choice that affects pooled clients differently than non-pooled ones.

Not a regression per se — but worth knowing if you instrument for retry behavior, since `ConnectionResetError` looks like a network issue, not a throttle.

### Finding E-4: Cumulative quota window remains the binding constraint at c >= 16

Even with connection reuse and the nginx 503 fix, the per-key sliding-window quota (estimated ~200 successful requests per ~5-15 minute window) still cuts off runs at c >= 16 with N=200. Three of our matrix runs completed only 5-28% of their target prompts before the quota kicked in; four more failed entirely on the initial-test probe.

For matrix-style benchmarks at higher concurrency to complete, the gateway team would need to either: (a) raise the per-key quota for benchmark accounts, (b) issue a sliding key rotation, or (c) document an "increased burst" pattern (e.g., 2000 requests / hour) so clients can pace themselves.

## Updated asks for the gateway operations team

| Original ask | Status after Phase D | Status after Phase E |
|---|---|---|
| 1. Replace TLS-reset with HTTP 429 + Retry-After | Partial: TLS reset gone; mix of 503/429 | Mostly addressed: 429 now dominant at high concurrency. Mix on lower paths. Retry-After still missing. |
| 2. Investigate non-monotonic failure pattern | Different shape; cumulative-window quota | Same — quota window still constrains at c>=16. Open. |
| 3. Add X-RateLimit-* hints | Not addressed | Not addressed. Open. |
| 4. Make 429 vs 503 consistent | New finding from D | Improved but still mixed. Open. |
| 5. Add Retry-After to throttle responses | New finding from D | Not addressed. Open. |
| 6. Document the rate limit parameters | New finding from D | Not addressed. Open. Critical for clients planning load patterns. |

Three new asks emerged in Phase E:

### Ask 7: Avoid connection-reset on kept-alive connections; prefer HTTP 429

When a request from a pooled connection hits the limit, returning HTTP 429 on the existing connection is friendlier to long-lived clients than closing the connection. The current behavior (server closes the connection, forcing client to reconnect) penalizes well-behaved clients that pool connections.

### Ask 8: Raise per-key quota for benchmark testing accounts

Current quota (~200 req / 5-15 min) is below what's needed for matrix benchmarks at c >= 16 with N=200. Either a benchmark-tier key with relaxed quota, or a documented bypass path for measured load testing, would let us produce data at the concurrency levels the production system is actually designed for.

### Ask 9: Update upstream vllm benchmark_serving.py with connection pooling

Independent of gonkascan: this affects anyone benchmarking remote LLM APIs with this tool. Plan to file a PR on vllm upstream so future users don't measure their own client-side TCP/TLS overhead as if it were server-side latency.

## Reproduction (Phase E)

Build the client image:

    cd scripts && docker build -t vllm-bench-client:v0.10.0 -f Dockerfile.bench .

Set API key:

    read -s -p "Paste API key: " GONKA_API_KEY && echo
    export GONKA_API_KEY

Run the matrix (with patched connection-pooling client):

    bash scripts/run_matrix_gateway_v4_phaseE.sh

The patched `backend_request_func.py` is mounted into the container at runtime; the runner script handles this automatically.

Total wall-clock for Phase E v2 matrix: ~50 minutes including retries.
Phase D for comparison: ~85 minutes for the same matrix shape.
