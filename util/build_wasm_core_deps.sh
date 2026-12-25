#!/usr/bin/env bash
set -euo pipefail

readonly TARGET=wasm32-unknown-emscripten
readonly ROOT="${WASM_CORE_DEPS_BUILD_ROOT:-${TMPDIR:-/tmp}/wasm-core-deps}"
readonly PREFIX="${WASM_CORE_DEPS_PREFIX:-$ROOT/install}"
readonly NUMERICS_PREFIX="${WASM_NUMERICS_PREFIX:?set WASM_NUMERICS_PREFIX to the qualified BLAS/LAPACK prefix}"
readonly LOCK="$(cd "$(dirname "$0")" && pwd)/wasm-deps.lock"
readonly JOBS="${CMAKE_BUILD_PARALLEL_LEVEL:-4}"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
for tool in curl sha256sum tar emconfigure emmake emcc em++ emcmake cmake ninja emar emranlib; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done
: "${FLANG:?set FLANG to the patched wasm32 Flang compiler}"
command -v "$FLANG" >/dev/null 2>&1 || die "Flang compiler does not resolve: $FLANG"
for library in libblas.a liblapack.a; do
  [[ -s "$NUMERICS_PREFIX/lib/$library" ]] || die "missing qualified numerical library: $NUMERICS_PREFIX/lib/$library"
done

mkdir -p "$ROOT/src" "$ROOT/build" "$PREFIX"
export CMAKE_BUILD_PARALLEL_LEVEL="$JOBS"
export AR=emar RANLIB=emranlib CC=emcc CXX=em++
export CFLAGS="-O2 -fPIC"
export CXXFLAGS="-O2 -fPIC -fwasm-exceptions"
export FC="$FLANG" F77="$FLANG"

locked_source() {
  local name="$1" line version filename digest url archive source
  line="$(awk -F '\t' -v wanted="$name" '$1 == wanted { print; found=1; exit } END { if (!found) exit 1 }' "$LOCK")" ||
    die "dependency is missing from lock: $name"
  IFS=$'\t' read -r _ version filename digest url _ <<< "$line"
  archive="$ROOT/$filename"
  source="$ROOT/src/$name-$version"
  if [[ ! -f "$archive" ]]; then
    curl --fail --location --retry 3 "$url" --output "$archive"
  fi
  printf '%s  %s\n' "$digest" "$archive" | sha256sum --check --strict
  rm -rf "$source"
  mkdir -p "$source"
  tar -xf "$archive" -C "$source" --strip-components=1
  printf '%s\n' "$source"
}

printf '%s\n' '=== Build static PCRE2 8-bit Unicode library ==='
pcre2_source="$(locked_source pcre2)"
(
  cd "$pcre2_source"
  emconfigure ./configure \
    --host="$TARGET" --prefix="$PREFIX" \
    --enable-static --disable-shared \
    --enable-pcre2-8 --disable-pcre2-16 --disable-pcre2-32 \
    --enable-unicode --disable-jit
  emmake make -j"$JOBS"
  emmake make install
)

printf '%s\n' '=== Build static zlib ==='
zlib_source="$(locked_source zlib)"
emcmake cmake -S "$zlib_source" -B "$ROOT/build/zlib" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DZLIB_BUILD_SHARED=OFF \
  -DZLIB_BUILD_STATIC=ON \
  -DZLIB_BUILD_TESTING=OFF \
  -DZLIB_BUILD_MINIZIP=OFF
cmake --build "$ROOT/build/zlib" --parallel "$JOBS"
cmake --install "$ROOT/build/zlib"

printf '%s\n' '=== Install header-only RapidJSON ==='
rapidjson_source="$(locked_source rapidjson)"
mkdir -p "$PREFIX/include"
cp -a "$rapidjson_source/include/rapidjson" "$PREFIX/include/"

printf '%s\n' '=== Build static SuiteSparse against qualified LP64 BLAS/LAPACK ==='
suitesparse_source="$(locked_source suitesparse)"
emcmake cmake -S "$suitesparse_source" -B "$ROOT/build/suitesparse" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_C_COMPILER=emcc \
  -DCMAKE_CXX_COMPILER=em++ \
  -DCMAKE_Fortran_COMPILER="$FLANG" \
  -DCMAKE_Fortran_COMPILER_TARGET="$TARGET" \
  -DCMAKE_Fortran_COMPILER_WORKS=YES \
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
  -DCMAKE_C_FLAGS="-O2 -fPIC" \
  -DCMAKE_CXX_FLAGS="-O2 -fPIC -fwasm-exceptions" \
  -DCMAKE_Fortran_FLAGS="--target=$TARGET -O2 -fPIC" \
  -DCMAKE_EXE_LINKER_FLAGS=-fwasm-exceptions \
  "-DCMAKE_PREFIX_PATH=$NUMERICS_PREFIX;$PREFIX" \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_STATIC_LIBS=ON \
  '-DSUITESPARSE_ENABLE_PROJECTS=suitesparse_config;amd;btf;camd;ccolamd;colamd;cholmod;cxsparse;klu;ldl;umfpack;spqr' \
  -DSUITESPARSE_USE_CUDA=OFF \
  -DSUITESPARSE_USE_OPENMP=OFF \
  -DSUITESPARSE_USE_PYTHON=OFF \
  -DSUITESPARSE_USE_64BIT_BLAS=OFF \
  -DSUITESPARSE_USE_STRICT=ON \
  -DCHOLMOD_PARTITION=OFF \
  -DBLA_VENDOR=Generic \
  -DBLA_SIZEOF_INTEGER=4 \
  -DBLAS_LIBRARIES="$NUMERICS_PREFIX/lib/libblas.a" \
  -DLAPACK_LIBRARIES="$NUMERICS_PREFIX/lib/liblapack.a"
cmake --build "$ROOT/build/suitesparse" --parallel "$JOBS"
cmake --install "$ROOT/build/suitesparse"

for library in libpcre2-8.a libz.a libamd.a libcamd.a libccolamd.a libcolamd.a \
               libcholmod.a libcxsparse.a libklu.a libldl.a libumfpack.a \
               libspqr.a libsuitesparseconfig.a; do
  [[ -s "$PREFIX/lib/$library" ]] || die "expected wasm32 dependency library not installed: $library"
done
[[ -f "$PREFIX/include/rapidjson/document.h" ]] || die 'RapidJSON headers were not installed'

printf 'WASM_CORE_DEPS_PREFIX=%s\n' "$PREFIX"
printf 'WASM_CORE_DEPS_TARGET=%s\n' "$TARGET"
printf 'WASM_CORE_DEPS_BUILD=pass\n'
