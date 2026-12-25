#!/usr/bin/env bash
# Build the pinned r-wasm patched LLVM Flang compiler and wasm Fortran runtime.
# Intended for CI runners with Emscripten, clang, cmake, ninja and git installed.
set -euo pipefail

readonly LLVM_REPOSITORY="https://github.com/precsim/llvm-project.git"
readonly LLVM_REVISION="72333ac4f7ddf7fff66772410e8863f08c7fe830"
readonly TARGET="wasm32-unknown-emscripten"
readonly ROOT="${FLANG_BUILD_ROOT:-$PWD/.flang-wasm-build}"
readonly PREFIX="${FLANG_PREFIX:-$ROOT/install}"
readonly SOURCE="$ROOT/llvm-project"
readonly BUILD="$ROOT/llvm-build"
readonly RUNTIME_BUILD="$ROOT/runtime-build"
readonly JOBS="${CMAKE_BUILD_PARALLEL_LEVEL:-2}"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
for tool in git cmake ninja clang clang++ emcc em++ emcmake em-config; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done

mkdir -p "$ROOT"
if [[ ! -d "$SOURCE/.git" ]]; then
  git init "$SOURCE"
  git -C "$SOURCE" remote add origin "$LLVM_REPOSITORY"
  git -C "$SOURCE" fetch --depth=1 origin "$LLVM_REVISION"
  git -C "$SOURCE" checkout --detach FETCH_HEAD
else
  actual="$(git -C "$SOURCE" rev-parse HEAD)"
  [[ "$actual" == "$LLVM_REVISION" ]] || die "existing LLVM checkout at $actual; expected $LLVM_REVISION"
fi

readonly ABI_PATCH="$PWD/util/patches/0001-wasm32-iso-c-binding-abi.patch"
if ! grep -q 'c_size_t = c_int32_t' "$SOURCE/flang-rt/lib/runtime/iso_c_binding.f90" || \
   ! grep -q 'c_unsigned_long = c_uint32_t' "$SOURCE/flang-rt/lib/runtime/iso_c_binding.f90"; then
  git -C "$SOURCE" apply --check --ignore-whitespace "$ABI_PATCH" || die "wasm32 ISO_C_BINDING patch does not apply"
  git -C "$SOURCE" apply --ignore-whitespace "$ABI_PATCH"
fi

export CMAKE_BUILD_PARALLEL_LEVEL="$JOBS"
export EM_LLVM_ROOT="$(em-config LLVM_ROOT)"
export PATH="$PREFIX/host/bin:$PREFIX/host/llvm/bin:$PATH"

cmake -G Ninja -S "$SOURCE/llvm" -B "$BUILD" \
  -DCMAKE_INSTALL_PREFIX="$PREFIX/host" \
  -DCMAKE_BUILD_TYPE=MinSizeRel \
  -DLLVM_DEFAULT_TARGET_TRIPLE="$TARGET" \
  -DLLVM_TARGETS_TO_BUILD=WebAssembly \
  '-DLLVM_ENABLE_PROJECTS=clang;flang;mlir;lld' \
  -DFLANG_INCLUDE_TESTS=OFF \
  -DFLANG_ENABLE_FLANG_RT=OFF \
  -DCMAKE_C_COMPILER=clang \
  -DCMAKE_CXX_COMPILER=clang++ \
  -DLLVM_USE_LINKER=lld \
  -DCMAKE_CXX_FLAGS=-DFLANG_WASM32_ABI
cmake --build "$BUILD" --target flang lld --parallel "$JOBS"

export PATH="$BUILD/bin:$PATH"
emcmake cmake -G Ninja -S "$SOURCE/runtimes" -B "$RUNTIME_BUILD" \
  -DCMAKE_BUILD_TYPE=MinSizeRel \
  -DLLVM_BINARY_DIR="$BUILD" \
  -DLLVM_ENABLE_RUNTIMES=flang-rt \
  -DLLVM_DEFAULT_TARGET_TRIPLE="$TARGET" \
  -DCMAKE_Fortran_COMPILER="$BUILD/bin/flang" \
  -DCMAKE_Fortran_COMPILER_WORKS=YES \
  -DFLANG_RT_INCLUDE_TESTS=OFF \
  -DFLANG_RT_FORTRAN_MODULES=ON
cmake --build "$RUNTIME_BUILD" --parallel "$JOBS"

mkdir -p "$PREFIX/host/bin" "$PREFIX/host/llvm/bin" "$PREFIX/host/include/flang" "$PREFIX/wasm/lib"
install -m 755 "$BUILD/bin/flang" "$PREFIX/host/bin/flang"
llvm_root="$(em-config LLVM_ROOT)"
cp -as "$llvm_root/." "$PREFIX/host/llvm/bin/"
rm -f "$PREFIX/host/llvm/bin/lld" "$PREFIX/host/llvm/bin/wasm-ld"
install -m 755 "$BUILD/bin/lld" "$PREFIX/host/llvm/bin/lld"
ln -s lld "$PREFIX/host/llvm/bin/wasm-ld"
runtime_archive="$(find "$RUNTIME_BUILD" -name libflang_rt.runtime.a -type f -print -quit)"
[[ -n "$runtime_archive" ]] || die "libflang_rt.runtime.a not found after runtime build"
install -m 644 "$runtime_archive" "$PREFIX/wasm/lib/libFortranRuntime.a"
find "$BUILD/include/flang" -type f -exec install -m 644 {} "$PREFIX/host/include/flang/" \; 2>/dev/null || true
find "$RUNTIME_BUILD" -path '*/finclude/flang/wasm32-unknown-emscripten/*.mod' -type f \
  -exec install -m 644 {} "$PREFIX/host/include/flang/" \;

printf 'LLVM_SOURCE_REVISION=%s\n' "$LLVM_REVISION"
printf 'EMSCRIPTEN_VERSION='
emcc --version
printf 'FLANG_VERSION='
"$PREFIX/host/bin/flang" --version
printf 'FLANG_PREFIX=%s\n' "$PREFIX"
printf 'FLANG_COMPILER=%s\n' "$PREFIX/host/bin/flang"
printf 'FLANG_WASM_RUNTIME=%s\n' "$PREFIX/wasm/lib/libFortranRuntime.a"
printf 'EM_LLVM_ROOT=%s\n' "$PREFIX/host/llvm/bin"
