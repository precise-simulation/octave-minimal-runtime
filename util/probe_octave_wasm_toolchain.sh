#!/usr/bin/env bash
set -euo pipefail

die() { printf 'error: %s\\n' "$*" >&2; exit 1; }

for tool in emcc em++ emcmake emmake; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found; activate the pinned Emscripten SDK"
done

printf '%s\\n' '=== Emscripten toolchain ==='
emcc --version
em++ --version

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/probe.c" <<'EOF'
extern int wasm_fortran_probe_(int *value);
int main(void) { int value = 40; return wasm_fortran_probe_(&value) == 42 ? 0 : 1; }
EOF
cat > "$tmp/probe.f90" <<'EOF'
      function wasm_fortran_probe(value) bind(C, name="wasm_fortran_probe_") result(answer)
        use iso_c_binding
        integer(c_int), intent(in) :: value
        integer(c_int) :: answer
        answer = value + 2
      end function
EOF

flang="${FLANG:-${FC:-}}"
if [[ -z "$flang" && -n "${FLANG_PREFIX:-}" ]]; then
  flang="$FLANG_PREFIX/host/bin/flang"
fi
if [[ -n "${FLANG_PREFIX:-}" && -d "$FLANG_PREFIX/host/llvm/bin" ]]; then
  export EM_LLVM_ROOT="$FLANG_PREFIX/host/llvm/bin"
  export PATH="$FLANG_PREFIX/host/bin:$PATH"
fi
if [[ -z "$flang" ]]; then
  echo 'Fortran ABI probe not run: FLANG (or FC) is unset.' >&2
  echo 'Use the patched r-wasm/flang-wasm toolchain; host gfortran objects cannot link into wasm32.' >&2
  exit 3
fi
command -v "$flang" >/dev/null 2>&1 || die "Fortran compiler does not resolve: $flang"

"$flang" --target=wasm32-unknown-emscripten -c "$tmp/probe.f90" -o "$tmp/probe-fortran.o" ||
  die 'Fortran compiler failed to emit a wasm32 object'
file "$tmp/probe-fortran.o" || true

runtime="${FLANG_WASM_RUNTIME:-}"
if [[ -z "$runtime" && -n "${FLANG_PREFIX:-}" ]]; then
  runtime="$FLANG_PREFIX/wasm/lib/libFortranRuntime.a"
fi
[[ -n "$runtime" && -f "$runtime" ]] || die 'set FLANG_WASM_RUNTIME to the wasm Fortran runtime archive'
emcc "$tmp/probe.c" "$tmp/probe-fortran.o" "$runtime" -o "$tmp/probe.js" ||
  die 'Fortran object/runtime is not link-compatible with Emscripten'
node "$tmp/probe.js" || die 'C/Fortran WASM ABI probe failed'
echo 'WASM_FORTRAN_ABI_PROBE=pass'
