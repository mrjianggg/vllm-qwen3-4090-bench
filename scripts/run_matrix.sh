#!/usr/bin/env bash
# ============================================================
# vLLM benchmark matrix runner
# Usage: bash run_matrix.sh <phase>
#   phase: A_eager | B_tuned
# ============================================================
set -euo pipefail

PHASE="${1:?usage: $0 <A_eager|B_tuned>}"
RESULT_DIR="$HOME/vllm-bench/results/phase${PHASE/A_eager/A-eager}"
RESULT_DIR="${RESULT_DIR/B_tuned/B-tuned}"
LOG_DIR="$HOME/vllm-bench/logs/$PHASE"

mkdir -p "$RESULT_DIR" "$LOG_DIR"

CONCURRENCIES=(1 4 16 32 64)
NUM_PROMPTS_BY_C=(30 80 200 200 200)
DATASETS=("random" "sharegpt")

IMG="vllm-bench-client:v0.10.0"
MODEL_DIR="/models/Qwen3-235B-A22B-Instruct-2507-FP8"
SERVED_NAME="qwen3-235b-a22b-fp8"

run_bench() {
  local dataset="$1"
  local concurrency="$2"
  local num_prompts="$3"
  local outfile="${dataset}_c${concurrency}_n${num_prompts}.json"
  local logfile="${LOG_DIR}/${outfile%.json}.log"

  echo ""
  echo "============================================================"
  echo "[$(date +%T)] Phase=$PHASE | Dataset=$dataset | Concurrency=$concurrency | N=$num_prompts"
  echo "============================================================"

  local extra_args=()
  if [ "$dataset" = "random" ]; then
    extra_args=(
      --random-input-len 1024
      --random-output-len 256
      --random-range-ratio 0
    )
  elif [ "$dataset" = "sharegpt" ]; then
    extra_args=(
      --dataset-path /datasets/ShareGPT_V3_unfiltered_cleaned_split.json
      --sharegpt-output-len 256
    )
  fi

  docker run --rm --gpus all --network host \
    -v "$HOME/vllm-bench/hf-cache:/models:ro" \
    -v "$RESULT_DIR:/results" \
    -v "$HOME/vllm-bench/datasets:/datasets:ro" \
    --entrypoint python3 \
    "$IMG" \
    /vllm-workspace/benchmarks/benchmark_serving.py \
      --backend openai-chat \
      --base-url http://127.0.0.1:8000 \
      --endpoint /v1/chat/completions \
      --model "$SERVED_NAME" \
      --tokenizer "$MODEL_DIR" \
      --dataset-name "$dataset" \
      "${extra_args[@]}" \
      --num-prompts "$num_prompts" \
      --max-concurrency "$concurrency" \
      --save-result \
      --save-detailed \
      --result-dir /results \
      --result-filename "$outfile" \
      --seed 42 \
      --metadata phase="$PHASE" dataset="$dataset" concurrency="$concurrency" \
      2>&1 | tee "$logfile"

  echo "[$(date +%T)] Saved: $RESULT_DIR/$outfile"
}

# Warm-up: 1 quick run, drop result
echo "[$(date +%T)] Warm-up..."
run_bench random 4 30 || true
rm -f "$RESULT_DIR/random_c4_n30.json"

# Full matrix
for ds in "${DATASETS[@]}"; do
  for i in "${!CONCURRENCIES[@]}"; do
    c="${CONCURRENCIES[$i]}"
    n="${NUM_PROMPTS_BY_C[$i]}"
    run_bench "$ds" "$c" "$n"
  done
done

echo ""
echo "============================================================"
echo "[$(date +%T)] DONE phase $PHASE"
echo "Results in: $RESULT_DIR"
echo "============================================================"
ls -la "$RESULT_DIR"
