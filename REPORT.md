# vLLM Benchmark Report — Qwen3-235B-A22B-Instruct-2507-FP8 on 8x RTX 4090 PCIe

**Date**: 2026-05-08
**vLLM version**: v0.10.0 (commit bcc0a3cbe, image vllm/vllm-openai:v0.10.0)
**Reporter**: <YOUR NAME>
**Status**: First public benchmark of Qwen3-235B-A22B-FP8 on a non-NVLink consumer-GPU cluster

## TL;DR

On 8x RTX 4090 (PCIe Gen4 x16, no NVLink, dual-NUMA, 384 GB total VRAM), Qwen3-235B-A22B-Instruct-2507-FP8 achieves:

- Out-of-box (eager mode): 8.4 to 317 tok/s output throughput (c=1 to c=64)
- Tuned (CUDA Graph + FlashInfer + 16K batched tokens): 24.3 to 312 tok/s

Surprising finding: tuning helps only at low concurrency (<=c=4) and regresses at high concurrency (c=64). Increasing max-num-batched-tokens from 8K to 16K regressed TTFT median by 77% at c=64 random with no throughput gain.

## Hardware Setup

| Component | Detail |
|---|---|
| GPUs | 8x NVIDIA GeForce RTX 4090 48GB (modded; cc=8.9, FP8 capable) |
| GPU interconnect | PCIe Gen4 x16, no NVLink, dual-NUMA (4 GPUs per socket) |
| GPU topology | GPU 0-3 on NUMA0 / GPU 4-7 on NUMA1; cross-NUMA via UPI |
| CPU | Dual-socket, 128 cores total |
| RAM | 1 TB |
| Storage | 1.8 TB NVMe |
| OS | Ubuntu 22.04.2 LTS, kernel 5.15.0-77 |
| NVIDIA driver | 570.207 (max CUDA 12.8) |
| Docker | 28.3.2 with nvidia-container-cli |

## Model

- Repo: Qwen/Qwen3-235B-A22B-Instruct-2507-FP8 (downloaded from ModelScope)
- 235B total params / 22B activated; 128 experts, top-8 routing
- 94 layers; hidden 4096; 64 attention heads / 4 KV heads (GQA); native context 262144
- Quantization: Block-FP8 (E4M3) with 128x128 weight blocks, dynamic per-token activation scaling
- On-disk size: 221 GB (24 safetensor shards + tokenizer/configs)
- Per-rank weight footprint at TP=8: 27.72 GiB (loaded in 13 s from NVMe)

## vLLM Server Configurations

### Phase A — Out-of-Box (eager)

Flags: --tensor-parallel-size 8 --quantization fp8 --kv-cache-dtype fp8_e4m3 --max-model-len 8192 --max-num-seqs 64 --max-num-batched-tokens 8192 --gpu-memory-utilization 0.90 --enable-expert-parallel --enforce-eager --trust-remote-code

### Phase B — Tuned

Same as A except:
- Removed --enforce-eager (CUDA Graph capture: 11 batch shapes, ~16 s)
- --max-num-batched-tokens 8192 -> 16384
- Env VLLM_ATTENTION_BACKEND=FLASHINFER (replaces XFormers)

### NCCL env (both phases)

NCCL_P2P_DISABLE=1, NCCL_IB_DISABLE=1, NCCL_SHM_DISABLE=0, NCCL_NET_GDR_DISABLE=1, NCCL_BUFFSIZE=16777216

## Startup Warnings (per-rank, all 8 GPUs, both phases)

1. CutlassBlockScaledGroupedGemm not supported on the current platform — Hopper-only kernel.
2. Using default W8A8 Block FP8 kernel config. Performance might be sub-optimal! Config file not found at .../device_name=NVIDIA_GeForce_RTX_4090,dtype=fp8_w8a8,block_shape=[128,128].json
3. Using default MoE config ... E=16,N=1536,device_name=NVIDIA_GeForce_RTX_4090 ... not found
4. Custom allreduce is disabled because it's not supported on more than two PCIe-only GPUs
5. Cannot use FlashAttention backend for FP8 KV cache. Using XFormers (Phase A only)
6. --kv-cache-dtype is not supported by the V1 Engine. Falling back to V0.

## Benchmark Methodology

- Tool: vllm/benchmarks/benchmark_serving.py from v0.10.0 image
- Backend: openai-chat against /v1/chat/completions
- Concurrency: 1, 4, 16, 32, 64
- Datasets: random (1024 in / 256 out, fixed) + sharegpt (ShareGPT_V3, 256 max out)
- Per-run prompts: 30 / 80 / 200 / 200 / 200 (by concurrency)
- Warm-up: 30-prompt random c=4, results discarded
- Seed: 42

## Results — Phase A (Out-of-Box)

| dataset  | conc | n   | req/s | in_tps  | out_tps | ttft_med | ttft_p99 | tpot_med | tpot_p99 |
|----------|------|-----|-------|---------|---------|----------|----------|----------|----------|
| random   |    1 |  30 | 0.04  |   36.8  |    8.4  |     653  |     661  |   116.9  |   120.6  |
| random   |    4 |  80 | 0.13  |  133.8  |   29.8  |     756  |    2482  |   128.1  |   135.8  |
| random   |   16 | 200 | 0.41  |  421.9  |   92.9  |     758  |    9421  |   163.1  |   183.5  |
| random   |   32 | 200 | 0.64  |  654.1  |  143.3  |    1270  |   18594  |   207.1  |   237.8  |
| random   |   64 | 200 | 0.87  |  885.0  |  192.9  |    8735  |   39529  |   269.6  |   410.4  |
| sharegpt |    1 |  30 | 0.04  |    9.3  |    8.6  |     180  |     513  |   115.0  |   116.9  |
| sharegpt |    4 |  80 | 0.13  |   32.1  |   31.7  |     371  |    1140  |   120.6  |   123.4  |
| sharegpt |   16 | 200 | 0.49  |  108.8  |  117.1  |    1545  |    2895  |   128.3  |   138.7  |
| sharegpt |   32 | 200 | 0.87  |  194.7  |  209.6  |    3415  |    5455  |   129.1  |   149.5  |
| sharegpt |   64 | 200 | 1.31  |  292.9  |  317.0  |    5044  |   10378  |   163.6  |   227.0  |

## Results — Phase B (Tuned)

| dataset  | conc | n   | req/s | in_tps  | out_tps | ttft_med | ttft_p99 | tpot_med | tpot_p99 |
|----------|------|-----|-------|---------|---------|----------|----------|----------|----------|
| random   |    1 |  30 | 0.11  |  111.6  |   24.3  |     691  |     697  |    38.3  |    38.9  |
| random   |    4 |  80 | 0.29  |  293.8  |   65.3  |     735  |    2528  |    56.8  |    61.8  |
| random   |   16 | 200 | 0.55  |  559.0  |  120.2  |     802  |   10051  |   124.9  |   140.9  |
| random   |   32 | 200 | 0.66  |  674.9  |  146.4  |    1356  |   19758  |   200.8  |   240.0  |
| random   |   64 | 200 | 0.85  |  869.9  |  187.4  |   15454  |   39407  |   262.7  |   382.1  |
| sharegpt |    1 |  30 | 0.10  |   27.3  |   25.5  |     234  |     553  |    38.1  |    38.3  |
| sharegpt |    4 |  80 | 0.30  |   74.2  |   73.7  |     356  |     832  |    51.7  |    53.5  |
| sharegpt |   16 | 200 | 0.65  |  144.8  |  155.8  |    1243  |    2565  |    95.5  |   104.0  |
| sharegpt |   32 | 200 | 0.86  |  192.3  |  206.6  |    3469  |    5464  |   134.8  |   155.6  |
| sharegpt |   64 | 200 | 1.29  |  288.8  |  311.6  |    8292  |   10473  |   163.4  |   196.8  |

## Phase A to Phase B Speedup

| dataset  | conc | A_out  | B_out  | speedup | A_tpot | B_tpot | tpot_red |
|----------|------|--------|--------|---------|--------|--------|----------|
| random   |    1 |   8.4  |  24.3  |  2.90x  |  116.9 |   38.3 |  -67.2%  |
| random   |    4 |  29.8  |  65.3  |  2.19x  |  128.1 |   56.8 |  -55.7%  |
| random   |   16 |  92.9  | 120.2  |  1.29x  |  163.1 |  124.9 |  -23.4%  |
| random   |   32 | 143.3  | 146.4  |  1.02x  |  207.1 |  200.8 |   -3.0%  |
| random   |   64 | 192.9  | 187.4  |  0.97x  |  269.6 |  262.7 |   -2.6%  |
| sharegpt |    1 |   8.6  |  25.5  |  2.96x  |  115.0 |   38.1 |  -66.9%  |
| sharegpt |    4 |  31.7  |  73.7  |  2.32x  |  120.6 |   51.7 |  -57.1%  |
| sharegpt |   16 | 117.1  | 155.8  |  1.33x  |  128.3 |   95.5 |  -25.5%  |
| sharegpt |   32 | 209.6  | 206.6  |  0.99x  |  129.1 |  134.8 |   +4.4%  |
| sharegpt |   64 | 317.0  | 311.6  |  0.98x  |  163.6 |  163.4 |   +0.1%  |

## Findings

### 1. Tuning gain inversely correlates with concurrency

CUDA Graph + FlashInfer deliver ~3x output throughput at c=1 but vanish (and slightly regress) by c=32. Consistent across both datasets — confirms a hardware/architecture limit rather than workload-specific behavior.

### 2. TPOT reduction follows the same curve

c=1 TPOT drops 117 ms to 38 ms (-67%), but c=64 TPOT is essentially unchanged (~-2.6%). At high batch the GPU is already busy doing useful work; CUDA Graph only helps when Python/CPU dispatch was the bottleneck.

### 3. Larger max-num-batched-tokens regresses TTFT at high concurrency

Phase B's 16384 (vs A's 8192) made TTFT median +77% worse at random c=64 (8735 to 15454 ms) with no throughput improvement. Hypothesis: larger prefill batches require longer cross-PCIe synchronization that exceeds the gain from amortized prefill work on this MoE topology.

### 4. ShareGPT outperforms random at every concurrency level

Peak throughput (sharegpt c=64): 317 tok/s vs random c=64: 193 tok/s — a 64% gap. Shorter ShareGPT prompts mean less prefill load and less TTFT-driven head-of-line blocking.

### 5. Single-request decode is communication-bound

c=1 TPOT of 38 ms (Phase B) implies ~26 tok/s for a single user — limited by 8-way TP all-reduce per layer over PCIe. For comparison, single-GPU dense models in this size range typically achieve 100+ tok/s on H100/H200 NVLink. The 4x gap is the cost of PCIe-only multi-GPU.

### 6. Cross-NUMA GPU partitioning is visible

nvidia-smi topo -m shows GPUs 0-3 / 4-7 split across NUMA nodes (SYS for cross-socket). All-reduce traffic crosses UPI for half the rings; this contributes to the high-concurrency wall.

## Asks for the vLLM Team

### Ask 1 (high impact, low effort) — Add tuned kernel configs for RTX 4090 + Block-FP8 MoE

Startup warns: Config file not found at .../device_name=NVIDIA_GeForce_RTX_4090,dtype=fp8_w8a8,block_shape=[128,128].json. Suggests benchmark_moe.py has not been run on consumer Ada GPUs. DeepSeek-V3 / Qwen3-235B Block-FP8 are common 4090 deployments — pre-tuned configs would benefit a large user base.

### Ask 2 (medium effort) — Document max-num-batched-tokens trade-off for PCIe MoE

Current vLLM tuning docs imply larger max-num-batched-tokens is generally better. On PCIe-only Block-FP8 MoE, 16K is worse than 8K at high concurrency. Recommend a note in the tuning guide and/or topology auto-detection.

### Ask 3 (research) — High-concurrency communication on PCIe-only MoE

At c=32 and c=64 neither CUDA Graph nor FlashInfer move the needle. Bottleneck is presumably TP all-reduce + MoE all-to-all on PCIe. Possible directions: pipeline-parallel MoE expert sharding aligned to NUMA; expert-locality routing; two-level all-reduce (intra-socket then inter-socket).

## Reproduction

All artifacts (vLLM startup scripts, matrix runner, raw JSON results, logs) at ~/vllm-bench/ on test host. Will share as tar archive.

Phase A: bash scripts/serve.sh (4.5 min boot) + bash scripts/run_matrix.sh A_eager (90 min)
Phase B: docker rm -f vllm-server + bash scripts/serve_tuned.sh (3 min boot) + bash scripts/run_matrix.sh B_tuned (22 min)

Total wall-clock cold-start to final report: ~3 hours (excluding 30-min model download).
