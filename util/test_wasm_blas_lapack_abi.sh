#!/usr/bin/env bash
set -euo pipefail

: "${FLANG:?set FLANG to the patched wasm32 Flang compiler}"
: "${FLANG_WASM_RUNTIME:?set FLANG_WASM_RUNTIME to libFortranRuntime.a}"
: "${WASM_NUMERICS_PREFIX:?set WASM_NUMERICS_PREFIX to the installed LAPACK prefix}"
for tool in emcc node; do
  command -v "$tool" >/dev/null 2>&1 || { echo "required tool not found: $tool" >&2; exit 1; }
done

root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

for library in libblas.a liblapack.a; do
  [[ -s "$WASM_NUMERICS_PREFIX/lib/$library" ]] || {
    echo "missing reference numerical library: $WASM_NUMERICS_PREFIX/lib/$library" >&2
    exit 1
  }
done

"$FLANG" --target=wasm32-unknown-emscripten -O2 -c \
  "$root/test/wasm_blas_lapack_abi_smoke.f90" -o "$tmp/fortran-smoke.o"
emcc -O2 \
  "$root/test/wasm_blas_lapack_abi_smoke.c" "$tmp/fortran-smoke.o" \
  "$WASM_NUMERICS_PREFIX/lib/liblapack.a" \
  "$WASM_NUMERICS_PREFIX/lib/libblas.a" "$FLANG_WASM_RUNTIME" \
  -lm -Wl,--fatal-warnings -sEXIT_RUNTIME=1 -sALLOW_MEMORY_GROWTH=1 \
  -o "$tmp/wasm-blas-lapack-smoke.js"
node "$tmp/wasm-blas-lapack-smoke.js" | tee "$tmp/output.txt"
grep -q '^WASM32_BLAS_LAPACK_ABI=pass$' "$tmp/output.txt"
echo 'WASM32_BLAS_LAPACK_QUALIFICATION=pass'
