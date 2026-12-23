#!/usr/bin/env bash
# Runtime compatibility gate for features known to exercise wasm32 descriptors
# and 64-bit Fortran runtime ABI entry points.
set -euo pipefail

: "${FLANG:?set FLANG to the patched Flang compiler}"
: "${FLANG_WASM_RUNTIME:?set FLANG_WASM_RUNTIME to libFortranRuntime.a}"
command -v emcc >/dev/null 2>&1 || { echo "emcc not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "node not found" >&2; exit 1; }

root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

"$FLANG" --target=wasm32-unknown-emscripten -O2 -S -emit-llvm \
  "$root/test/flang_wasm_runtime_smoke.f90" -o "$tmp/smoke.ll"
echo '=== Fortran runtime call signatures ==='
grep -n -E -C 5 'FortranAioOutputInteger64|FortranAioInquireLogical|FortranAioInquireInteger64|FortranAioInquireCharacter|FortranAioSetRec|FortranAioSetPos|FortranAValueAt|FortranADescriptorAt|FortranASumInteger8|FortranAReduceInteger8Ref|FortranAReduceInteger8Value|FortranACount|FortranASystemClockCount|FortranASize' \
  "$tmp/smoke.ll" || true

"$FLANG" --target=wasm32-unknown-emscripten -O2 \
  -c "$root/test/flang_wasm_runtime_smoke.f90" -o "$tmp/smoke.o"
emcc "$tmp/smoke.o" "$FLANG_WASM_RUNTIME" \
  -Wl,--fatal-warnings \
  -sEXIT_RUNTIME=1 -sNODERAWFS=1 -O2 -o "$tmp/smoke.js"
node "$tmp/smoke.js" | tee "$tmp/output.txt"

grep -q 'sum= *15' "$tmp/output.txt"
grep -q 'count8= *5' "$tmp/output.txt"
grep -q 'pointer= *7, *9' "$tmp/output.txt"
grep -q 'temporary-stack= *2' "$tmp/output.txt"
grep -q 'integer8= *42' "$tmp/output.txt"
grep -q 'sum8= *66' "$tmp/output.txt"
grep -q 'reduce8= *66' "$tmp/output.txt"
grep -q 'size8= *3' "$tmp/output.txt"
grep -q 'direct= *66' "$tmp/output.txt"
grep -q 'stream= *66' "$tmp/output.txt"
grep -q 'inquire= *F' "$tmp/output.txt"
echo 'FLANG_WASM_RUNTIME_SMOKE=pass'
