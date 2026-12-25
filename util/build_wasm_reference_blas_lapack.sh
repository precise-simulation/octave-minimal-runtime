#!/usr/bin/env bash
set -euo pipefail

readonly VERSION=3.12.1
readonly SHA256=2ca6407a001a474d4d4d35f3a61550156050c48016d949f0da0529c0aa052422
readonly URL="https://github.com/Reference-LAPACK/lapack/archive/refs/tags/v${VERSION}.tar.gz"
readonly ROOT="${WASM_NUMERICS_BUILD_ROOT:-${TMPDIR:-/tmp}/wasm-reference-lapack-${VERSION}}"
readonly PREFIX="${WASM_NUMERICS_PREFIX:-$ROOT/install}"
readonly ARCHIVE="$ROOT/lapack-${VERSION}.tar.gz"
readonly SOURCE="$ROOT/lapack-${VERSION}"
readonly BUILD="$ROOT/build"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
for tool in curl sha256sum tar emcmake cmake ninja emcc emar emranlib; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done
: "${FLANG:?set FLANG to the patched wasm32 Flang compiler}"
command -v "$FLANG" >/dev/null 2>&1 || die "Flang compiler does not resolve: $FLANG"

mkdir -p "$ROOT" "$PREFIX"
if [[ ! -f "$ARCHIVE" ]]; then
  curl --fail --location --retry 3 "$URL" --output "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum --check --status ||
  die "LAPACK ${VERSION} source archive SHA-256 mismatch"
if [[ ! -f "$SOURCE/CMakeLists.txt" ]]; then
  tar -xzf "$ARCHIVE" -C "$ROOT"
fi

# LAPACK 3.12.1 unconditionally configures LAPACKE/include even when LAPACKE
# and CBLAS are disabled. That optional header-generation directory runs
# CMake's FortranCInterface_VERIFY(), which attempts a native-style C/Fortran
# executable link and fails for the Emscripten wasm32 target. Octave links the
# Fortran BLAS/LAPACK ABI directly; it does not consume LAPACKE headers here.
# Skip only that optional header directory, leaving the Fortran numerical
# library sources and their actual C/Fortran ABI qualification untouched.
readonly TOP_CMAKE="$SOURCE/CMakeLists.txt"
if grep -Fqx 'add_subdirectory(LAPACKE/include)' "$TOP_CMAKE"; then
  sed -i '/^add_subdirectory(LAPACKE\/include)$/d' "$TOP_CMAKE"
elif grep -Fq 'add_subdirectory(LAPACKE/include)' "$TOP_CMAKE"; then
  die "unexpected LAPACKE include declaration in $TOP_CMAKE"
fi

export EM_CACHE="${EM_CACHE:-$ROOT/emscripten-cache}"
emcmake cmake -S "$SOURCE" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_C_COMPILER=emcc \
  -DCMAKE_Fortran_COMPILER="$FLANG" \
  -DCMAKE_Fortran_COMPILER_TARGET=wasm32-unknown-emscripten \
  -DCMAKE_Fortran_COMPILER_WORKS=YES \
  -DCMAKE_Fortran_FLAGS="--target=wasm32-unknown-emscripten -O2 -fPIC" \
  -DCMAKE_C_FLAGS="-O2 -fPIC" \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DCMAKE_AR=emar \
  -DCMAKE_RANLIB=emranlib \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_TESTING=OFF \
  -DCBLAS=OFF \
  -DLAPACKE=OFF
if [[ "${WASM_NUMERICS_CONFIGURE_ONLY:-0}" == 1 ]]; then
  printf 'WASM_REFERENCE_LAPACK_CONFIGURE=pass\n'
  exit 0
fi
cmake --build "$BUILD" --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-4}"
cmake --install "$BUILD"

for library in libblas.a liblapack.a; do
  [[ -s "$PREFIX/lib/$library" ]] || die "expected installed library not found: $PREFIX/lib/$library"
done
printf 'WASM_REFERENCE_LAPACK_VERSION=%s\n' "$VERSION"
printf 'WASM_NUMERICS_PREFIX=%s\n' "$PREFIX"
