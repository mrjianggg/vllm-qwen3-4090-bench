#!/usr/bin/env python3
"""Aggregate Phase A/B/C benchmark results with three-way comparison."""
import json
import sys
from pathlib import Path

def load_results(d, exclude_substr=None):
    rows = []
    for f in sorted(Path(d).glob("*.json")):
        if exclude_substr and exclude_substr in f.name:
            continue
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
            "completed": data.get("completed", 0),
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
    hdr = f"{'dataset':<10} {'conc':>4} {'n':>4} {'ok':>4} {'req/s':>6} {'in_tps':>7} {'out_tps':>7} {'ttft_med':>9} {'ttft_p99':>9} {'tpot_med':>9}"
    print(hdr)
    print("-" * len(hdr))
    rows.sort(key=lambda r: (r["dataset"], r["conc"]))
    for r in rows:
        print(f"{r['dataset']:<10} {r['conc']:>4d} {r['n']:>4d} {r['completed']:>4d} "
              f"{r['req_per_s']:>6.2f} {r['in_tok_s']:>7.1f} {r['out_tok_s']:>7.1f} "
              f"{r['ttft_med']:>9.0f} {r['ttft_p99']:>9.0f} {r['tpot_med']:>9.1f}")

def compare(rows1, rows2, label1, label2):
    idx1 = {(r["dataset"], r["conc"]): r for r in rows1}
    idx2 = {(r["dataset"], r["conc"]): r for r in rows2}
    keys = sorted(set(idx1) & set(idx2))
    if not keys:
        print(f"\n=== {label1} vs {label2}: NO COMMON KEYS ===")
        return
    print(f"\n=== {label1} vs {label2} (out_tok/s; positive ratio = {label2} faster) ===")
    print(f"{'dataset':<10} {'conc':>4} {'1_out':>8} {'2_out':>8} {'ratio':>7}  {'1_ttft':>8} {'2_ttft':>8} {'ratio':>7}")
    print("-" * 80)
    for k in keys:
        a, b = idx1[k], idx2[k]
        out_ratio = b["out_tok_s"] / max(a["out_tok_s"], 0.001)
        ttft_ratio = b["ttft_med"] / max(a["ttft_med"], 0.001)
        print(f"{k[0]:<10} {k[1]:>4d} {a['out_tok_s']:>8.2f} {b['out_tok_s']:>8.2f} "
              f"{out_ratio:>6.2f}x  {a['ttft_med']:>8.0f} {b['ttft_med']:>8.0f} {ttft_ratio:>6.2f}x")

if __name__ == "__main__":
    base = Path.home() / "vllm-bench/results"
    
    
    c = load_results(base / "phaseC-gateway", exclude_substr="mini_smoke")
    
    
    fmt(c, "Phase C — gonkascan gateway (production API)")
    

    

    

