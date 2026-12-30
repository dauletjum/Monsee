#!/bin/sh
# Build Telegram TinyASR and fetch the English/Russian/Ukrainian pack.
set -eu
ROOT="${MONSEE_TINYASR_DIR:-$HOME/Library/Application Support/Monsee/tinyasr}"
SRC="$ROOT/src"
LIB="$ROOT/lib"
mkdir -p "$ROOT" "$LIB" "$ROOT/models"

if ! command -v cargo >/dev/null 2>&1; then
  echo "error: Rust is missing. Install it with: brew install rust" >&2
  exit 1
fi

if [ ! -d "$SRC/.git" ]; then
  git clone --depth 1 --filter=blob:none --sparse https://github.com/dkaraush/tinyasr.git "$SRC"
  (
    cd "$SRC"
    git sparse-checkout set --skip-checks src include Cargo.toml README.md LICENSE
  )
fi

# Upstream ships a staticlib. A cdylib lets the Python brain load TinyASR.
(
  cd "$SRC"
  unset CARGO_TARGET_DIR
  cargo rustc --release --features c-api --crate-type cdylib
)

DYLIB=""
for candidate in \
  "$SRC/target/release/libtinyasr.dylib" \
  "$SRC/target/release/deps/libtinyasr.dylib"
do
  if [ -f "$candidate" ]; then
    DYLIB="$candidate"
    break
  fi
done
if [ -z "$DYLIB" ]; then
  echo "error: TinyASR dylib was not built" >&2
  exit 1
fi
cp "$DYLIB" "$LIB/libtinyasr.dylib"
echo "tinyasr library: $LIB/libtinyasr.dylib"
echo "tinyasr runtime ready"
