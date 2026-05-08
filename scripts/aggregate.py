#!/usr/bin/env python3
"""Aggregate benchmark JSON files into a comparison table."""
import json
import sys
from pathlib import Path

def load_results(d):
    rows = []
    for f in sorted(Path(d).glob("*.json")):
        try:
            data = json.load(open(f))
        except Exception as e:
            print(f"  skip {f.name}: {e}", file=sys.stderr)
            continue
        rows.append({
            "file": f.name,
            "phase": data.get("phase") or (data.get("metadata") or {}).get("phase", "?"),
            "dataset": data.get("dataset") or data.get("dataset_name", "?"),
            "conc": data.get("max_concurrency", 0),
            "n": data.get("num_prompts", 0),
            "dur_s": data.get("duration", 0),
            "req_per_s": data.get("request_throughput", 0),
            "in_tok_s": data.get("total_input_tokens", 0) / max(data.get("duration", 1), 1),
            "out_tok_s": data.get("output_throughput", 0),
            "ttft_med": data.get("median_ttft_ms", 0),
            "ttft_p99": data.get("p99_ttft_ms", 0),
            "tpot_med": data.get("median_tpot_ms", 0),
            "tpot_p99": data.get("p99_tpot_ms", 0),
            "itl_med": data.get("median_itl_ms", 0),
            "itl_p99": data.get("p99_itl_ms", 0),
        })
    return rows

def fmt(rows, label):
    if not rows:
        print(f"\n=== {label}: NO RESULTS ===")
        return
    print(f"\n=== {label} ({len(rows)} runs) ===")
    hdr = f"{'dataset':<10} {'conc':>4} {'n':>4} {'req/s':>7} {'in_tps':>8} {'out_tps':>8} {'ttft_med':>9} {'ttft_p99':>9} {'tpot_med':>9} {'tpot_p99':>9}"
    print(hdr)
    print("-" * len(hdr))
    rows.sort(key=lambda r: (r["dataset"], r["conc"]))
    for r in rows:
        print(f"{r['dataset']:<10} {r['conc']:>4d} {r['n']:>4d} "
              f"{r['req_per_s']:>7.2f} {r['in_tok_s']:>8.1f} {r['out_tok_s']:>8.1f} "
              f"{r['ttft_med']:>9.0f} {r['ttft_p99']:>9.0f} "
              f"{r['tpot_med']:>9.1f} {r['tpot_p99']:>9.1f}")

def compare(a_rows, b_rows):
    print("\n=== A_eager vs B_tuned (output_tok/s; positive = B faster) ===")
    a_idx = {(r["dataset"], r["conc"]): r for r in a_rows}
    b_idx = {(r["dataset"], r["conc"]): r for r in b_rows}
    keys = sorted(set(a_idx) & set(b_idx))
    print(f"{'dataset':<10} {'conc':>4} {'A_out':>8} {'B_out':>8} {'speedup':>8}  {'A_tpot':>8} {'B_tpot':>8} {'tpot_red':>8}")
    print("-" * 80)
    for k in keys:
        a, b = a_idx[k], b_idx[k]
        speedup = b["out_tok_s"] / max(a["out_tok_s"], 0.001)
        tpot_red = (1 - b["tpot_med"] / max(a["tpot_med"], 0.001)) * 100
        print(f"{k[0]:<10} {k[1]:>4d} {a['out_tok_s']:>8.2f} {b['out_tok_s']:>8.2f} "
              f"{speedup:>7.2f}x  {a['tpot_med']:>8.1f} {b['tpot_med']:>8.1f} "
              f"{tpot_red:>7.1f}%")

if __name__ == "__main__":
    base = Path.home() / "vllm-bench/results"
    a_rows = load_results(base / "phaseA-eager")
    b_rows = load_results(base / "phaseB-tuned")
    fmt(a_rows, "Phase A (eager / out-of-box)")
    fmt(b_rows, "Phase B (tuned)")
    if a_rows and b_rows:
        compare(a_rows, b_rows)
