#!/usr/bin/env bash
set -euo pipefail

BASE_DIR="${HOME}/.english-optimizer"
VENV_DIR="${BASE_DIR}/venvs/sensevoice"
MODELS_DIR="${BASE_DIR}/models"
MODEL_NAME="sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"
MODEL_DIR="${MODELS_DIR}/${MODEL_NAME}"
MODEL_ARCHIVE="${MODELS_DIR}/${MODEL_NAME}.tar.bz2"
MODEL_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/${MODEL_NAME}.tar.bz2"

mkdir -p "${BASE_DIR}/venvs" "${MODELS_DIR}"

# Prefer Python 3.13 (broad prebuilt wheel support for sherpa-onnx on Apple Silicon)
PYTHON_BIN=""
for candidate in /opt/homebrew/bin/python3.13 /usr/local/bin/python3.13 /opt/homebrew/bin/python3.12 /usr/local/bin/python3.12 python3; do
  if command -v "${candidate}" >/dev/null 2>&1; then
    PYTHON_BIN="$(command -v "${candidate}")"
    break
  fi
done

if [[ -z "${PYTHON_BIN}" ]]; then
  echo "❌ Python 3 is required." >&2
  exit 1
fi

if [[ ! -x "${VENV_DIR}/bin/python" ]]; then
  echo "🐍 Creating isolated SenseVoice venv at ${VENV_DIR} (using ${PYTHON_BIN})..."
  if command -v uv >/dev/null 2>&1; then
    uv venv --python "${PYTHON_BIN}" "${VENV_DIR}"
  else
    "${PYTHON_BIN}" -m venv "${VENV_DIR}"
  fi
fi

echo "📦 Installing sherpa-onnx and numpy..."
if command -v uv >/dev/null 2>&1; then
  uv pip install --python "${VENV_DIR}/bin/python" --upgrade sherpa-onnx numpy
else
  "${VENV_DIR}/bin/pip" install --upgrade sherpa-onnx numpy
fi

if [[ ! -f "${MODEL_DIR}/model.int8.onnx" && ! -f "${MODEL_DIR}/model.onnx" ]]; then
  echo "⬇️  Downloading ${MODEL_NAME} (~230MB)..."
  curl -L --fail --progress-bar "${MODEL_URL}" -o "${MODEL_ARCHIVE}.part"
  mv "${MODEL_ARCHIVE}.part" "${MODEL_ARCHIVE}"
  echo "📦 Extracting ${MODEL_NAME}..."
  tar -xjf "${MODEL_ARCHIVE}" -C "${MODELS_DIR}"
  rm -f "${MODEL_ARCHIVE}"
  echo "✅ SenseVoiceSmall model ready at ${MODEL_DIR}"
else
  echo "✅ SenseVoiceSmall model already exists at ${MODEL_DIR}"
fi

echo "🔍 Verifying SenseVoiceSmall runtime..."
"${VENV_DIR}/bin/python" -c '
import os, sherpa_onnx, numpy as np
model_dir = os.path.expanduser("~/.english-optimizer/models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17")
model_file = os.path.join(model_dir, "model.int8.onnx")
if not os.path.exists(model_file):
    model_file = os.path.join(model_dir, "model.onnx")
tokens_file = os.path.join(model_dir, "tokens.txt")
rec = sherpa_onnx.OfflineRecognizer.from_sense_voice(
    model=model_file,
    tokens=tokens_file,
    num_threads=4,
    use_itn=True,
    language="auto",
)
s = rec.create_stream()
s.accept_waveform(16000, np.zeros(16000, dtype=np.float32))
rec.decode_stream(s)
print("✅ Verified sherpa-onnx SenseVoiceSmall OK:", os.path.basename(model_file))
'

echo ""
echo "🎉 Ready! Select 'SenseVoiceSmall (Local ONNX)' or 'Auto' in UMic → Models."
