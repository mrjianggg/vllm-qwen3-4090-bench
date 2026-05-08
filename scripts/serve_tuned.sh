#!/usr/bin/env bash
set -euo pipefail

# ============================================================
# Phase B — TUNED config
# 关键改动 vs Phase A:
#   1) 去掉 --enforce-eager → 启用 CUDA Graph（首次启动 +5min 编译）
#   2) --max-num-batched-tokens 8192 → 16384（更大 prefill batch）
#   3) 加 VLLM_ATTENTION_BACKEND=FLASHINFER（如果可用）
#   4) NCCL 通信 buffer 调优
# ============================================================

VLLM_IMAGE="${VLLM_IMAGE:-vllm/vllm-openai:v0.10.0}"
MODEL_DIR="/models/Qwen3-235B-A22B-Instruct-2507-FP8"
SERVED_NAME="qwen3-235b-a22b-fp8"
PORT="${PORT:-8000}"
HOST_MODELS_DIR="$HOME/vllm-bench/hf-cache"
LOG="$HOME/vllm-bench/logs/vllm-server-tuned.log"

mkdir -p "$(dirname $LOG)"
echo "[$(date '+%F %T')] Starting TUNED vLLM ($VLLM_IMAGE)..." | tee -a "$LOG"

docker rm -f vllm-server 2>/dev/null || true

docker run -d \
  --name vllm-server \
  --gpus all \
  --shm-size=64g \
  --ipc=host \
  -p ${PORT}:8000 \
  -v ${HOST_MODELS_DIR}:/models:ro \
  -e NCCL_DEBUG=WARN \
  -e NCCL_IB_DISABLE=1 \
  -e NCCL_P2P_DISABLE=1 \
  -e NCCL_SHM_DISABLE=0 \
  -e NCCL_NET_GDR_DISABLE=1 \
  -e NCCL_BUFFSIZE=16777216 \
  -e CUDA_DEVICE_ORDER=PCI_BUS_ID \
  -e VLLM_WORKER_MULTIPROC_METHOD=spawn \
  -e VLLM_ATTENTION_BACKEND=FLASHINFER \
  "$VLLM_IMAGE" \
    --model "$MODEL_DIR" \
    --served-model-name "$SERVED_NAME" \
    --tensor-parallel-size 8 \
    --quantization fp8 \
    --kv-cache-dtype fp8_e4m3 \
    --max-model-len 8192 \
    --max-num-seqs 64 \
    --max-num-batched-tokens 16384 \
    --gpu-memory-utilization 0.90 \
    --enable-expert-parallel \
    --trust-remote-code \
    --disable-log-requests

echo "[$(date '+%F %T')] Container started: $(docker ps --filter name=vllm-server --format '{{.ID}} {{.Status}}')"
echo "Stream logs: docker logs -f vllm-server"
echo ""
echo "TUNED config takes ~10-15 min (CUDA Graph compilation)."
echo "Watch for 'Application startup complete'."
