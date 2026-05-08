#!/usr/bin/env bash
# 用法：safe-download.sh <model_id> <local_dir_name>
# 例：safe-download.sh Qwen/Qwen3-235B-A22B-Instruct-2507-FP8 Qwen3-235B-A22B-Instruct-2507-FP8

set -euo pipefail

MODEL_ID="${1:?usage: $0 <model_id> <local_dir_name>}"
DIR_NAME="${2:?usage: $0 <model_id> <local_dir_name>}"

LOCAL_DIR="$HOME/vllm-bench/hf-cache/$DIR_NAME"
LOG="$HOME/vllm-bench/logs/download-$DIR_NAME.log"

# 三重保险：限带宽 + 限并发 + 降优先级
source "$HOME/vllm-bench/dl-env/bin/activate"

echo "[$(date '+%F %T')] start: $MODEL_ID -> $LOCAL_DIR" | tee -a "$LOG"

MODELSCOPE_PARALLEL_DOWNLOAD=4 \
  ionice -c 3 nice -n 19 \
  trickle -d 30000 -u 5000 \
  modelscope download \
    --model "$MODEL_ID" \
    --local_dir "$LOCAL_DIR" \
  2>&1 | tee -a "$LOG"

echo "[$(date '+%F %T')] done"  | tee -a "$LOG"
