#!/usr/bin/env bash
set -euo pipefail

MODELS_DIR="${HOME}/.english-optimizer/models"
MODEL_FILE="${MODELS_DIR}/ggml-large-v3-turbo-q5_0.bin"
MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"

if ! command -v brew >/dev/null 2>&1; then
  echo "❌ Homebrew is required: https://brew.sh" >&2
  exit 1
fi

if ! command -v whisper-server >/dev/null 2>&1; then
  echo "🍺 Installing whisper-cpp (Metal GPU accelerated)..."
  brew install whisper-cpp
else
  echo "✅ whisper-server already installed: $(command -v whisper-server)"
fi

mkdir -p "${MODELS_DIR}"
if [[ ! -f "${MODEL_FILE}" ]]; then
  echo "⬇️  Downloading ggml-large-v3-turbo-q5_0.bin (~574MB) to ${MODEL_FILE}..."
  curl -L --fail --progress-bar "${MODEL_URL}" -o "${MODEL_FILE}.part"
  mv "${MODEL_FILE}.part" "${MODEL_FILE}"
  echo "✅ Model downloaded!"
else
  echo "✅ Model already exists: ${MODEL_FILE}"
fi

echo ""
echo "🎉 Ready! Restart UMic (or click 'Reload Config') to use persistent Metal GPU whisper-server (~0.3-0.5s STT)."
