# vLLM Benchmark — Qwen3-235B-A22B-FP8 on 8x RTX 4090 PCIe

Full benchmark of Qwen3-235B-A22B-Instruct-2507-FP8 on a non-NVLink consumer-GPU cluster (8x RTX 4090 48GB, PCIe Gen4 x16, dual-NUMA).

## TL;DR

- Phase A (out-of-box, eager): 8.4 to 317 tok/s output throughput (c=1 to c=64)
- Phase B (tuned, CUDA Graph + FlashInfer + 16K batched): 24.3 to 312 tok/s
- Surprise: tuning helps only at low concurrency. At c=64, Phase B is ~3% slower than A on both datasets.
- Larger max-num-batched-tokens (8K to 16K) regressed TTFT median by +77% at c=64 random with no throughput gain.

See REPORT.md for the full report (hardware, methodology, findings, asks for the vLLM team).

## Contents

- REPORT.md — Full benchmark report
- DISCUSSION_POST.md — Short version for GitHub Discussion submission
- results/phaseA-eager/ — Raw JSON, 10 runs (out-of-box config)
- results/phaseB-tuned/ — Raw JSON, 10 runs (tuned config)
- logs/ — Server startup logs + per-run benchmark client logs
- scripts/ — Server startup scripts, benchmark matrix runner, aggregator

## Quick Reproduction

    bash scripts/serve.sh                  # Phase A: 4.5 min boot
    bash scripts/run_matrix.sh A_eager     # 90 min, 10 runs
    docker rm -f vllm-server
    bash scripts/serve_tuned.sh            # Phase B: 3 min boot
    bash scripts/run_matrix.sh B_tuned     # 22 min, 10 runs
    python3 scripts/aggregate.py           # Compare A vs B

vLLM v0.10.0 image, NVIDIA driver 570.207, CUDA 12.8.
