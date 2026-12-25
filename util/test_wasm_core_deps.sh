#!/usr/bin/env bash
set -euo pipefail

: "${WASM_CORE_DEPS_PREFIX:?set WASM_CORE_DEPS_PREFIX}"
: "${WASM_NUMERICS_PREFIX:?set WASM_NUMERICS_PREFIX}"
: "${FLANG_WASM_RUNTIME:?set FLANG_WASM_RUNTIME}"
command -v em++ >/dev/null 2>&1 || { echo 'em++ not found' >&2; exit 1; }

root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

suite_libs=(
  libumfpack.a libspqr.a libklu.a libcholmod.a libamd.a libcamd.a
  libccolamd.a libcolamd.a libbtf.a libcxsparse.a libldl.a libsuitesparseconfig.a
)
suite_paths=()
for library in "${suite_libs[@]}"; do
  suite_paths+=("$WASM_CORE_DEPS_PREFIX/lib/$library")
done
for library in libpcre2-8.a libz.a "${suite_libs[@]}"; do
  [[ -s "$WASM_CORE_DEPS_PREFIX/lib/$library" ]] || {
    echo "missing wasm32 dependency: $WASM_CORE_DEPS_PREFIX/lib/$library" >&2
    exit 1
  }
done
for library in libblas.a liblapack.a; do
  [[ -s "$WASM_NUMERICS_PREFIX/lib/$library" ]] || {
    echo "missing qualified numerical dependency: $WASM_NUMERICS_PREFIX/lib/$library" >&2
    exit 1
  }
done

em++ -O2 -fwasm-exceptions \
  -I"$WASM_CORE_DEPS_PREFIX/include" \
  -I"$WASM_CORE_DEPS_PREFIX/include/suitesparse" \
  "$root/test/wasm_core_deps_smoke.cpp" \
  -Wl,--start-group \
  "${suite_paths[@]}" \
  "$WASM_NUMERICS_PREFIX/lib/liblapack.a" \
  "$WASM_NUMERICS_PREFIX/lib/libblas.a" \
  -Wl,--end-group \
  "$WASM_CORE_DEPS_PREFIX/lib/libpcre2-8.a" \
  "$WASM_CORE_DEPS_PREFIX/lib/libz.a" \
  "${FLANG_WASM_RUNTIME}" -lm \
  -sEXIT_RUNTIME=1 -sALLOW_MEMORY_GROWTH=1 \
  -o "$tmp/wasm-core-deps-smoke.js"

node "$tmp/wasm-core-deps-smoke.js" | tee "$tmp/output.txt"
grep -q '^WASM_CORE_DEPENDENCIES=pass$' "$tmp/output.txt"
echo 'WASM_CORE_DEPENDENCIES_SMOKE=pass'
