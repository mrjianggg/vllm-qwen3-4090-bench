#!/usr/bin/env bash
# Phase C v2 — with retry for transient gateway errors
set -uo pipefail

PHASE="E_gateway"
RESULT_DIR="$HOME/vllm-bench/results/phaseE-gateway"
LOG_DIR="$HOME/vllm-bench/logs/$PHASE"
mkdir -p "$RESULT_DIR" "$LOG_DIR"

if [ -z "${GONKA_API_KEY:-}" ]; then
  echo "ERROR: GONKA_API_KEY not set"; exit 1
fi

CONCURRENCIES=(1 4 16 32 64)
NUM_PROMPTS_BY_C=(30 80 200 200 200)
DATASETS=("random" "sharegpt")

IMG="vllm-bench-client:v0.10.0"
BASE_URL="https://api.gonkascan.com"
MODEL_ID="Qwen/Qwen3-235B-A22B-Instruct-2507-FP8"
TOKENIZER="/models/Qwen3-235B-A22B-Instruct-2507-FP8"

run_bench_once() {
  local dataset="$1"; local concurrency="$2"; local num_prompts="$3"; local attempt="$4"
  local outfile="${dataset}_c${concurrency}_n${num_prompts}.json"
  local logfile="${LOG_DIR}/${outfile%.json}_a${attempt}.log"
  local extra=()
  if [ "$dataset" = "random" ]; then
    extra=(--random-input-len 1024 --random-output-len 256 --random-range-ratio 0)
  else
    extra=(--dataset-path /datasets/ShareGPT_V3_unfiltered_cleaned_split.json --sharegpt-output-len 256)
  fi

  docker run --rm --gpus all --network host \
    -v "$HOME/vllm-bench/hf-cache:/models:ro" \
    -v "$RESULT_DIR:/results" \
    -v "$HOME/vllm-bench/datasets:/datasets:ro" \
    -v "$HOME/vllm-bench/scripts/patched/backend_request_func.py:/vllm-workspace/benchmarks/backend_request_func.py:ro" \
    -e OPENAI_API_KEY="$GONKA_API_KEY" \
    --entrypoint python3 "$IMG" \
    /vllm-workspace/benchmarks/benchmark_serving.py \
      --backend openai-chat --base-url "$BASE_URL" --endpoint /v1/chat/completions \
      --model "$MODEL_ID" --tokenizer "$TOKENIZER" \
      --dataset-name "$dataset" "${extra[@]}" \
      --num-prompts "$num_prompts" --max-concurrency "$concurrency" \
      --save-result --save-detailed --result-dir /results \
      --result-filename "$outfile" --seed 42 \
      --metadata phase="$PHASE" dataset="$dataset" concurrency="$concurrency" \
      2>&1 | tee "$logfile"
  return ${PIPESTATUS[0]}
}

run_with_retry() {
  local ds="$1"; local c="$2"; local n="$3"
  echo ""
  echo "================================================================"
  echo "[$(date +%T)] Phase=$PHASE | Dataset=$ds | Conc=$c | N=$n"
  echo "================================================================"
  for a in 1 2 3; do
    if [ $a -gt 1 ]; then
      echo "[$(date +%T)] Retry $a/3 — sleeping 30s first"
      sleep 30
    fi
    if run_bench_once "$ds" "$c" "$n" "$a"; then
      echo "[$(date +%T)] ✅ ${ds}_c${c}_n${n} OK"
      sleep 10
      return 0
    fi
    echo "[$(date +%T)] ⚠️ Attempt $a failed"
  done
  echo "[$(date +%T)] ❌ FAILED after 3 retries: ${ds}_c${c}_n${n}"
  return 1
}

# Warm-up
echo "[$(date +%T)] Warm-up..."
run_with_retry random 4 30 || true
rm -f "$RESULT_DIR/random_c4_n30.json"

# Matrix
declare -a FAILED=()
for ds in "${DATASETS[@]}"; do
  for i in "${!CONCURRENCIES[@]}"; do
    c="${CONCURRENCIES[$i]}"; n="${NUM_PROMPTS_BY_C[$i]}"
    if ! run_with_retry "$ds" "$c" "$n"; then
      FAILED+=("${ds}_c${c}_n${n}")
    fi
  done
done

echo ""
echo "================================================================"
echo "[$(date +%T)] Phase C v2 DONE"
echo "================================================================"
ls -la "$RESULT_DIR"
echo ""
if [ ${#FAILED[@]} -gt 0 ]; then
  echo "⚠️ Failed runs after 3 retries:"
  printf '  - %s\n' "${FAILED[@]}"
else
  echo "✅ All 10 runs succeeded"
fi
