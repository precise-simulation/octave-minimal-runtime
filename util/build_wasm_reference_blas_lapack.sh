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
curl --fail --location --retry 3 "$URL" --output "$ARCHIVE"
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum --check --status ||
  die "LAPACK ${VERSION} source archive SHA-256 mismatch"
tar -xzf "$ARCHIVE" -C "$ROOT"

# The reference build uses only the Fortran BLAS/LAPACK entry points.  LAPACK
# still configures its optional C-interface header directories when CBLAS and
# LAPACKE are disabled; their FortranCInterface_VERIFY link test misidentifies
# the patched cross-target Flang symbol spelling.  The C/Fortran ABI is tested
# directly by our wasm32 smoke executable, so skip only those unused checks.
for cmake_file in CBLAS/include/CMakeLists.txt LAPACKE/include/CMakeLists.txt; do
  sed -i '/FortranCInterface_VERIFY()/d' "$SOURCE/$cmake_file"
done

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
cmake --build "$BUILD" --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-4}"
cmake --install "$BUILD"

for library in libblas.a liblapack.a; do
  [[ -s "$PREFIX/lib/$library" ]] || die "expected installed library not found: $PREFIX/lib/$library"
done
printf 'WASM_REFERENCE_LAPACK_VERSION=%s\n' "$VERSION"
printf 'WASM_NUMERICS_PREFIX=%s\n' "$PREFIX"
