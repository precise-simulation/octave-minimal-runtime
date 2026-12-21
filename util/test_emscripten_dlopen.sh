#!/usr/bin/env bash
# Verify the MAIN_MODULE/SIDE_MODULE + filesystem + dlopen path used by the
# planned Octave shared-library layout.
set -euo pipefail
command -v emcc >/dev/null 2>&1 || { echo "emcc not found" >&2; exit 1; }
command -v em++ >/dev/null 2>&1 || { echo "em++ not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "node not found" >&2; exit 1; }

root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

em++ "$root/test/wasm_dlopen_side.cpp" -std=c++17 -O0 -g -fwasm-exceptions -fPIC -shared \
  -sSIDE_MODULE=2 -sASSERTIONS=1 -o libprobe.so
em++ "$root/test/wasm_dlopen_main.cpp" -std=c++17 -O0 -g -fwasm-exceptions \
  -sWASM_EXCEPTIONS=1 -sMAIN_MODULE=1 -sFORCE_FILESYSTEM=1 -sEXIT_RUNTIME=1 \
  -sASSERTIONS=1 --preload-file libprobe.so@/libprobe.so -o main.js
ls -l main.js main.wasm main.data libprobe.so
timeout 30s node --trace-uncaught main.js
