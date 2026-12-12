#!/usr/bin/env bash
set -euo pipefail

EXPECTED_ARPACK_VERSION="3.9.1"

usage() {
  cat <<'EOF'
Usage: build_arpack_macos.sh \
  --source-archive FILE --lock-file FILE --prefix DIR --work-dir DIR \
  --provenance-file FILE --openblas-prefix DIR --deployment-target VERSION \
  [--openblas-version VERSION] [--jobs N]

Build the pinned serial ARPACK-NG dependency for the macOS Octave runtime.
The source archive must already exist and match the arpack-ng entry in the lock.
EOF
}

source_archive=""
lock_file=""
prefix=""
work_dir=""
provenance_file=""
openblas_prefix=""
openblas_version=""
deployment_target=""
jobs="$(sysctl -n hw.ncpu 2>/dev/null || printf '3')"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source-archive) source_archive="$2"; shift 2 ;;
    --lock-file) lock_file="$2"; shift 2 ;;
    --prefix) prefix="$2"; shift 2 ;;
    --work-dir) work_dir="$2"; shift 2 ;;
    --provenance-file) provenance_file="$2"; shift 2 ;;
    --openblas-prefix) openblas_prefix="$2"; shift 2 ;;
    --openblas-version) openblas_version="$2"; shift 2 ;;
    --deployment-target) deployment_target="$2"; shift 2 ;;
    --jobs) jobs="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'error: unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

for required_name in source_archive lock_file prefix work_dir provenance_file openblas_prefix deployment_target; do
  if [[ -z "${!required_name}" ]]; then
    printf 'error: --%s is required\n' "${required_name//_/-}" >&2
    usage >&2
    exit 2
  fi
done
if [[ ! "$jobs" =~ ^[1-9][0-9]*$ ]]; then
  printf 'error: --jobs must be a positive integer: %s\n' "$jobs" >&2
  exit 2
fi
if [[ ! "$deployment_target" =~ ^[0-9]+\.[0-9]+$ ]]; then
  printf 'error: invalid --deployment-target: %s\n' "$deployment_target" >&2
  exit 2
fi

for command_name in awk brew clang cmake find grep otool sed shasum sort tar; do
  command -v "$command_name" >/dev/null 2>&1 || {
    printf 'error: required command is missing: %s\n' "$command_name" >&2
    exit 1
  }
done

source_archive="$(cd "$(dirname "$source_archive")" && pwd -P)/$(basename "$source_archive")"
lock_file="$(cd "$(dirname "$lock_file")" && pwd -P)/$(basename "$lock_file")"
openblas_prefix="$(cd "$openblas_prefix" && pwd -P)"
if [[ ! -f "$source_archive" ]]; then
  printf 'error: source archive is missing: %s\n' "$source_archive" >&2
  exit 1
fi
if [[ ! -f "$lock_file" ]]; then
  printf 'error: dependency lock is missing: %s\n' "$lock_file" >&2
  exit 1
fi
if [[ ! -f "$openblas_prefix/lib/libopenblas.dylib" ]]; then
  printf 'error: OpenBLAS dylib is missing under: %s\n' "$openblas_prefix" >&2
  exit 1
fi

lock_line="$(
  awk -F '\t' '
    $1 == "arpack-ng" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r dependency_name dependency_version dependency_archive dependency_sha256 dependency_url <<<"$lock_line"
if [[ "$dependency_name" != arpack-ng || "$dependency_version" != "$EXPECTED_ARPACK_VERSION" ]]; then
  printf 'error: expected arpack-ng %s in lock, got: %s %s\n' \
    "$EXPECTED_ARPACK_VERSION" "$dependency_name" "$dependency_version" >&2
  exit 1
fi
if [[ "$(basename "$source_archive")" != "$dependency_archive" ]]; then
  printf 'error: source archive name does not match lock: %s != %s\n' \
    "$(basename "$source_archive")" "$dependency_archive" >&2
  exit 1
fi
printf '%s  %s\n' "$dependency_sha256" "$source_archive" | shasum -a 256 --check

if [[ -e "$prefix" ]] && [[ -n "$(find "$prefix" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
  printf 'error: ARPACK prefix must be empty: %s\n' "$prefix" >&2
  exit 1
fi
if [[ -e "$work_dir" ]] && [[ -n "$(find "$work_dir" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
  printf 'error: ARPACK work directory must be empty: %s\n' "$work_dir" >&2
  exit 1
fi

mkdir -p "$prefix" "$work_dir" "$(dirname "$provenance_file")"
prefix="$(cd "$prefix" && pwd -P)"
work_dir="$(cd "$work_dir" && pwd -P)"
provenance_dir="$(cd "$(dirname "$provenance_file")" && pwd -P)"
provenance_file="$provenance_dir/$(basename "$provenance_file")"

gcc_prefix="$(brew --prefix gcc)"
gfortran="$(find "$gcc_prefix/bin" -maxdepth 1 -type f -name 'gfortran-*' | sort | tail -n 1)"
if [[ ! -x "$gfortran" ]]; then
  printf 'error: Homebrew gfortran was not found under: %s\n' "$gcc_prefix" >&2
  exit 1
fi

source_dir="$work_dir/source"
build_dir="$work_dir/build"
mkdir -p "$source_dir" "$build_dir"
tar -xzf "$source_archive" -C "$source_dir" --strip-components=1
test -f "$source_dir/CMakeLists.txt"

export CC=clang
export FC="$gfortran"
export F77="$gfortran"
export MACOSX_DEPLOYMENT_TARGET="$deployment_target"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1780272000}"
export TZ=UTC
export LANG=C
export LC_ALL=C

compile_flags="-O2 -g0 -mmacosx-version-min=$deployment_target -ffile-prefix-map=$source_dir=/usr/src/arpack-ng-$dependency_version -fdebug-prefix-map=$source_dir=/usr/src/arpack-ng-$dependency_version -ffile-prefix-map=$build_dir=/usr/src/arpack-ng-build -fdebug-prefix-map=$build_dir=/usr/src/arpack-ng-build"
export CFLAGS="$compile_flags"
export FFLAGS="$compile_flags"
export FCFLAGS="$compile_flags"

cmake_args=(
  -S "$source_dir"
  -B "$build_dir"
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_C_COMPILER=clang
  -DCMAKE_Fortran_COMPILER="$gfortran"
  -DCMAKE_INSTALL_PREFIX="$prefix"
  -DCMAKE_INSTALL_LIBDIR=lib
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$deployment_target"
  -DBUILD_SHARED_LIBS=ON
  -DMPI=OFF
  -DICB=OFF
  -DINTERFACE64=OFF
  -DPYTHON3=OFF
  -DEXAMPLES=OFF
  -DTESTS=OFF
  -DBLA_VENDOR=OpenBLAS
  -DBLAS_LIBRARIES="$openblas_prefix/lib/libopenblas.dylib"
  -DLAPACK_LIBRARIES="$openblas_prefix/lib/libopenblas.dylib"
)
cmake "${cmake_args[@]}"
cmake --build "$build_dir" --parallel "$jobs"
cmake --install "$build_dir"

arpack_dylib="$(find "$prefix/lib" -maxdepth 1 -type f -name 'libarpack*.dylib' -print -quit)"
if [[ -z "$arpack_dylib" || ! -f "$arpack_dylib" ]]; then
  printf 'error: ARPACK shared library was not installed under: %s\n' "$prefix/lib" >&2
  exit 1
fi
if [[ ! -f "$prefix/lib/pkgconfig/arpack.pc" ]]; then
  printf 'error: ARPACK pkg-config metadata was not installed: %s\n' "$prefix/lib/pkgconfig/arpack.pc" >&2
  exit 1
fi

arpack_otool="$(otool -L "$arpack_dylib")"
if grep -E 'libmpi|libopen-pal|libpmix' <<<"$arpack_otool" >/dev/null; then
  printf 'error: serial ARPACK unexpectedly links MPI runtime libraries:\n%s\n' "$arpack_otool" >&2
  exit 1
fi
if ! grep -F 'libopenblas' <<<"$arpack_otool" >/dev/null; then
  printf 'error: ARPACK does not link the requested OpenBLAS:\n%s\n' "$arpack_otool" >&2
  exit 1
fi

cmake_version="$(cmake --version | sed -n '1p')"
clang_version="$(clang --version | sed -n '1p')"
gfortran_version="$("$gfortran" --version | sed -n '1p')"
if [[ -n "$openblas_version" ]]; then
  openblas_description="openblas $openblas_version"
else
  openblas_description="$(brew list --versions openblas | sed -n '1p')"
fi
{
  printf 'name=%s\n' "$dependency_name"
  printf 'version=%s\n' "$dependency_version"
  printf 'source_archive=%s\n' "$dependency_archive"
  printf 'source_sha256=%s\n' "$dependency_sha256"
  printf 'source_url=%s\n' "$dependency_url"
  printf 'deployment_target=%s\n' "$deployment_target"
  printf 'build_type=Release\n'
  printf 'build_shared_libs=ON\n'
  printf 'mpi=OFF\n'
  printf 'icb=OFF\n'
  printf 'interface64=OFF\n'
  printf 'python3=OFF\n'
  printf 'examples=OFF\n'
  printf 'tests=OFF\n'
  printf 'blas_vendor=OpenBLAS\n'
  printf 'source_date_epoch=%s\n' "$SOURCE_DATE_EPOCH"
  printf 'openblas=%s\n' "$openblas_description"
  printf 'cmake=%s\n' "$cmake_version"
  printf 'clang=%s\n' "$clang_version"
  printf 'gfortran=%s\n' "$gfortran_version"
} > "$provenance_file"

printf 'arpack_prefix=%s\n' "$prefix"
printf 'arpack_dylib=%s\n' "$arpack_dylib"
printf 'arpack_provenance=%s\n' "$provenance_file"
