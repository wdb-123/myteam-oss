#!/usr/bin/env bash
# Serve an open-weights computer-use model for Myteam's remote desktop mode on your own GPU.
# Run on the GPU computer (for example the 4090 48G) as a normal user. Listens on 127.0.0.1 only;
# reach it from the Mac through an SSH tunnel (see docs/REMOTE_OPERATOR.md). Nothing here is a paid service.
#
#   bash serve-vllm.sh        # Holo4-35B-A3B FP8 from ModelScope: 37.6 GB of weights, needs a free 48 GB card
#
# Weights come from ModelScope (modelscope.cn), not Hugging Face, into $WEIGHTS. Apache 2.0.
set -euo pipefail
MODEL=${MODEL:-Hcompany/Holo4-35B-A3B-FP8}
NAME=${NAME:-holo4-35b-a3b}          # what Myteam sends as the model name
PORT=${PORT:-8000}
# FP8 weights alone are 37.6 GB; the rest of the card holds the KV cache. Lower CONTEXT if it runs out of memory.
SHARE=${SHARE:-0.92}
CONTEXT=${CONTEXT:-32768}
# One owner drives one computer; vLLM's default of 256 parallel sequences does not fit beside 35 GB of weights.
SEQS=${SEQS:-4}
VENV=${VENV:-$HOME/.local/share/myteam-operator/venv}
WEIGHTS=${WEIGHTS:-$HOME/.local/share/myteam-operator/models/${MODEL##*/}}

if ! command -v nvidia-smi >/dev/null; then echo "没有找到 NVIDIA 显卡驱动。" >&2; exit 1; fi
nvidia-smi --query-gpu=name,memory.used,memory.total --format=csv,noheader
if [[ ! -x $VENV/bin/vllm || ! -x $VENV/bin/modelscope ]]; then
  # Recent vLLM needs Python 3.11+, and many Ubuntu installs have neither pip nor venv. uv brings its own
  # Python into $HOME without sudo. The index defaults to a mirror reachable from China; override with INDEX.
  echo "第一次使用：在 $VENV 安装 vLLM 和 ModelScope 下载工具（只装在这个目录，不动系统 Python）。"
  UV=$(command -v uv || echo "$HOME/.local/share/myteam-operator/bin/uv")
  if [[ ! -x $UV ]]; then
    echo "没有找到 uv。请先装 uv（https://docs.astral.sh/uv/），或把 uv 放到 $UV。" >&2; exit 1
  fi
  export UV_INDEX_URL=${INDEX:-https://mirrors.aliyun.com/pypi/simple/}
  "$UV" venv --python 3.12 "$VENV"
  "$UV" pip install --python "$VENV/bin/python" 'vllm>=0.28' modelscope
fi
if [[ ! -f $WEIGHTS/config.json ]]; then
  echo "从 ModelScope 下载 $MODEL 到 $WEIGHTS（约 38 GB，可中断后重跑续传）。"
  "$VENV/bin/modelscope" download --model "$MODEL" --local_dir "$WEIGHTS"
fi
exec "$VENV/bin/vllm" serve "$WEIGHTS" --served-model-name "$NAME" \
  --host 127.0.0.1 --port "$PORT" \
  --max-model-len "$CONTEXT" --gpu-memory-utilization "$SHARE" --max-num-seqs "$SEQS" --enable-prefix-caching \
  --chat-template-content-format openai \
  --enable-auto-tool-choice --tool-call-parser qwen3_coder --reasoning-parser qwen3 \
  --limit-mm-per-prompt '{"image":1,"video":0}' ${API_KEY:+--api-key "$API_KEY"}
