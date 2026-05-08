# Benchmark: Qwen3-235B-A22B-Instruct-2507-FP8 on 8× RTX 4090 PCIe (no NVLink)

vLLM v0.10.0 / driver 570.207. Full report: <attach REPORT.md>

## TL;DR

|                           | c=1   | c=4   | c=16  | c=32  | c=64  |
|---------------------------|-------|-------|-------|-------|-------|
| **A (eager) random tok/s**     | 8.4   | 29.8  | 92.9  | 143.3 | 192.9 |
| **B (CUDA Graph + FlashInfer + 16K bt) random tok/s** | 24.3  | 65.3  | 120.2 | 146.4 | 187.4 |
| Speedup                   | 2.90× | 2.19× | 1.29× | 1.02× | **0.97×** |

Same pattern on ShareGPT (peak 317 tok/s out @ c=64).

## Surprising findings

1. **Tuning helps only at low concurrency**. By c=64, B is 3% slower than A — both datasets, both random and sharegpt.
2. **`max-num-batched-tokens=16384` regressed TTFT median by +77%** (c=64 random: 8735 → 15454 ms) without throughput gain.
3. **Per-GPU all-reduce on PCIe is the wall**. CUDA Graph eliminates Python overhead, FlashInfer accelerates attention — neither addresses the dominant TP-all-reduce/MoE-all-to-all on PCIe.

## Asks

1. **Pre-tuned Block-FP8/MoE configs for RTX 4090** — startup warns `Config file not found at .../device_name=NVIDIA_GeForce_RTX_4090,...`. Running `benchmark_moe.py` once and shipping the JSONs would help a large 4090-cluster user base.
2. **Document `max-num-batched-tokens` non-monotonicity on PCIe MoE** — current default tuning guide implies larger is better.
3. **PCIe-aware MoE communication** — open-ended ask; possibly NUMA-aligned expert sharding or two-level all-reduce.

Happy to share raw JSON, server startup scripts, and full logs (~50 MB tarball).
