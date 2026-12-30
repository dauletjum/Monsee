#!/bin/sh
# Download Monsee's local neural voices and the Piper runtime.
# Models stay in ~/Library/Application Support/Monsee/tts, outside Git.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SUPPORT="$HOME/Library/Application Support/Monsee/tts"
VENV="$ROOT/.venv"
UV="$(command -v uv || true)"
mkdir -p "$SUPPORT"

fetch() {
  dest="$1"
  url="$2"
  if [ -f "$dest" ]; then
    return 0
  fi
  curl -L --fail --retry 3 -o "$dest.part" "$url"
  mv "$dest.part" "$dest"
}

fetch "$SUPPORT/ru_RU-irina-medium.onnx" \
  "https://huggingface.co/rhasspy/piper-voices/resolve/main/ru/ru_RU/irina/medium/ru_RU-irina-medium.onnx"
fetch "$SUPPORT/ru_RU-irina-medium.onnx.json" \
  "https://huggingface.co/rhasspy/piper-voices/resolve/main/ru/ru_RU/irina/medium/ru_RU-irina-medium.onnx.json"
fetch "$SUPPORT/en_US-amy-medium.onnx" \
  "https://huggingface.co/rhasspy/piper-voices/resolve/main/en/en_US/amy/medium/en_US-amy-medium.onnx"
fetch "$SUPPORT/en_US-amy-medium.onnx.json" \
  "https://huggingface.co/rhasspy/piper-voices/resolve/main/en/en_US/amy/medium/en_US-amy-medium.onnx.json"

if [ -x "$VENV/bin/python" ]; then
  if ! "$VENV/bin/python" -c 'import piper_tts' 2>/dev/null; then
    WHEEL_URL="https://github.com/OHF-Voice/piper1-gpl/releases/download/v1.9.2/piper_tts-1.9.2-cp39-abi3-macosx_11_0_arm64.whl"
    WHEEL="/tmp/piper_tts-1.9.2-cp39-abi3-macosx_11_0_arm64.whl"
    if [ ! -f "$WHEEL" ]; then
      curl -L --fail --retry 3 -o "$WHEEL" "$WHEEL_URL"
    fi
    echo "447eb299213b9629ca89f453934ae73f7044693332ac7e3a353a4207974d5b55  $WHEEL" | shasum -a 256 -c - || exit 1
    if [ -n "$UV" ]; then
      "$UV" pip install --quiet --python "$VENV/bin/python" "$WHEEL"
    else
      "$VENV/bin/python" -m pip install --quiet --disable-pip-version-check "$WHEEL"
    fi
  fi
fi

echo "    neural voices in $SUPPORT"
