#!/usr/bin/env bash
set -euo pipefail

EXPECTED_OPENBLAS_VERSION="0.3.34"
OPENBLAS_DYNAMIC_LIST="HASWELL SKYLAKEX"
OPENBLAS_MAX_THREADS="64"

usage() {
  cat <<'EOF'
Usage: build_openblas_macos.sh \
  --source-archive FILE --lock-file FILE --prefix DIR --work-dir DIR \
  --provenance-file FILE --deployment-target VERSION [--jobs N]

Build the pinned compact x86_64 OpenBLAS dependency for the macOS Octave runtime.
The source archive must already exist and match the openblas entry in the lock.
EOF
}

source_archive=""
lock_file=""
prefix=""
work_dir=""
provenance_file=""
deployment_target=""
jobs="$(sysctl -n hw.ncpu 2>/dev/null || printf '3')"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source-archive) source_archive="$2"; shift 2 ;;
    --lock-file) lock_file="$2"; shift 2 ;;
    --prefix) prefix="$2"; shift 2 ;;
    --work-dir) work_dir="$2"; shift 2 ;;
    --provenance-file) provenance_file="$2"; shift 2 ;;
    --deployment-target) deployment_target="$2"; shift 2 ;;
    --jobs) jobs="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'error: unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

for required_name in source_archive lock_file prefix work_dir provenance_file deployment_target; do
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
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != x86_64 ]]; then
  printf 'error: compact OpenBLAS build requires x86_64 macOS\n' >&2
  exit 1
fi

for command_name in awk brew clang file find grep make nm otool sed shasum sort tar; do
  command -v "$command_name" >/dev/null 2>&1 || {
    printf 'error: required command is missing: %s\n' "$command_name" >&2
    exit 1
  }
done

source_archive="$(cd "$(dirname "$source_archive")" && pwd -P)/$(basename "$source_archive")"
lock_file="$(cd "$(dirname "$lock_file")" && pwd -P)/$(basename "$lock_file")"
if [[ ! -f "$source_archive" ]]; then
  printf 'error: source archive is missing: %s\n' "$source_archive" >&2
  exit 1
fi
if [[ ! -f "$lock_file" ]]; then
  printf 'error: dependency lock is missing: %s\n' "$lock_file" >&2
  exit 1
fi

lock_line="$(
  awk -F '\t' '
    $1 == "openblas" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r dependency_name dependency_version dependency_archive dependency_sha256 dependency_url <<<"$lock_line"
if [[ "$dependency_name" != openblas || "$dependency_version" != "$EXPECTED_OPENBLAS_VERSION" ]]; then
  printf 'error: expected openblas %s in lock, got: %s %s\n' \
    "$EXPECTED_OPENBLAS_VERSION" "$dependency_name" "$dependency_version" >&2
  exit 1
fi
if [[ "$(basename "$source_archive")" != "$dependency_archive" ]]; then
  printf 'error: source archive name does not match lock: %s != %s\n' \
    "$(basename "$source_archive")" "$dependency_archive" >&2
  exit 1
fi
printf '%s  %s\n' "$dependency_sha256" "$source_archive" | shasum -a 256 --check

if [[ -e "$prefix" ]] && [[ -n "$(find "$prefix" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
  printf 'error: OpenBLAS prefix must be empty: %s\n' "$prefix" >&2
  exit 1
fi
if [[ -e "$work_dir" ]] && [[ -n "$(find "$work_dir" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
  printf 'error: OpenBLAS work directory must be empty: %s\n' "$work_dir" >&2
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
mkdir -p "$source_dir"
tar -xzf "$source_archive" -C "$source_dir" --strip-components=1
test -f "$source_dir/Makefile"

export MACOSX_DEPLOYMENT_TARGET="$deployment_target"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1780272000}"
export TZ=UTC
export LANG=C
export LC_ALL=C

compile_flags="-O2 -g0 -mmacosx-version-min=$deployment_target -ffile-prefix-map=$source_dir=/usr/src/OpenBLAS-$dependency_version -fdebug-prefix-map=$source_dir=/usr/src/OpenBLAS-$dependency_version -ffile-prefix-map=$work_dir=/usr/src/openblas-build -fdebug-prefix-map=$work_dir=/usr/src/openblas-build"
link_flags="-mmacosx-version-min=$deployment_target -Wl,-headerpad_max_install_names"
options=(
  CC=clang
  CXX=clang++
  FC="$gfortran"
  HOSTCC=clang
  BINARY=64
  TARGET=PRESCOTT
  DYNAMIC_ARCH=1
  "DYNAMIC_LIST=$OPENBLAS_DYNAMIC_LIST"
  NUM_THREADS="$OPENBLAS_MAX_THREADS"
  USE_THREAD=1
  USE_OPENMP=0
  NO_AFFINITY=1
  INTERFACE64=0
  CONSISTENT_FPCSR=1
  NO_STATIC=1
  COMMON_OPT="$compile_flags"
  LDFLAGS="$link_flags"
)

pushd "$source_dir" >/dev/null
make -j"$jobs" "${options[@]}" shared
make PREFIX="$prefix" "${options[@]}" install
popd >/dev/null

openblas_link="$prefix/lib/libopenblas.dylib"
if [[ ! -e "$openblas_link" ]]; then
  printf 'error: OpenBLAS shared library was not installed: %s\n' "$openblas_link" >&2
  exit 1
fi
openblas_dylib="$(cd "$(dirname "$openblas_link")" && pwd -P)/$(basename "$(readlink "$openblas_link" 2>/dev/null || printf '%s' "$openblas_link")")"
if [[ ! -f "$openblas_dylib" ]]; then
  openblas_dylib="$(find "$prefix/lib" -maxdepth 1 -type f -name 'libopenblas*.dylib' -print -quit)"
fi
if [[ -z "$openblas_dylib" || ! -f "$openblas_dylib" ]]; then
  printf 'error: OpenBLAS versioned dylib is missing under: %s\n' "$prefix/lib" >&2
  exit 1
fi
if ! file "$openblas_dylib" | grep -F 'x86_64' >/dev/null; then
  printf 'error: OpenBLAS dylib is not x86_64: %s\n' "$(file "$openblas_dylib")" >&2
  exit 1
fi

defined_symbols="$(nm -jU "$openblas_dylib")"
for dynamic_core in PRESCOTT HASWELL SKYLAKEX; do
  for required_symbol in "_gotoblas_$dynamic_core" "_dgemm_kernel_$dynamic_core"; do
    if ! grep -Fx "$required_symbol" <<<"$defined_symbols" >/dev/null; then
      printf 'error: OpenBLAS dylib is missing dynamic core symbol: %s\n' "$required_symbol" >&2
      exit 1
    fi
  done
done

probe_source="$work_dir/openblas-config-probe.c"
probe_binary="$work_dir/openblas-config-probe"
cat > "$probe_source" <<'EOF'
#include <stdio.h>
extern char *openblas_get_config(void);
extern char *openblas_get_corename(void);
extern int openblas_get_parallel(void);
int main(void) {
  printf("config=%s\n", openblas_get_config());
  printf("core=%s\n", openblas_get_corename());
  printf("parallel=%d\n", openblas_get_parallel());
  return 0;
}
EOF
clang -mmacosx-version-min="$deployment_target" \
  "$probe_source" -L"$prefix/lib" -lopenblas -Wl,-rpath,"$prefix/lib" \
  -o "$probe_binary"
probe_output="$("$probe_binary")"
printf '%s\n' "$probe_output"
grep -F 'DYNAMIC_ARCH' <<<"$probe_output" >/dev/null
grep -F "MAX_THREADS=$OPENBLAS_MAX_THREADS" <<<"$probe_output" >/dev/null
grep -F 'parallel=1' <<<"$probe_output" >/dev/null
if grep -F 'USE64BITINT' <<<"$probe_output" >/dev/null; then
  printf 'error: OpenBLAS unexpectedly uses the ILP64 interface:\n%s\n' "$probe_output" >&2
  exit 1
fi

openblas_bytes="$(stat -f '%z' "$openblas_dylib")"
openblas_sha256="$(shasum -a 256 "$openblas_dylib" | awk '{print $1}')"
clang_version="$(clang --version | sed -n '1p')"
gfortran_version="$("$gfortran" --version | sed -n '1p')"
{
  printf 'name=%s\n' "$dependency_name"
  printf 'version=%s\n' "$dependency_version"
  printf 'source_archive=%s\n' "$dependency_archive"
  printf 'source_sha256=%s\n' "$dependency_sha256"
  printf 'source_url=%s\n' "$dependency_url"
  printf 'deployment_target=%s\n' "$deployment_target"
  printf 'target=PRESCOTT\n'
  printf 'dynamic_arch=1\n'
  printf 'dynamic_list=%s\n' "${OPENBLAS_DYNAMIC_LIST// /,}"
  printf 'effective_dynamic_cores=PRESCOTT,%s\n' "${OPENBLAS_DYNAMIC_LIST// /,}"
  printf 'num_threads=%s\n' "$OPENBLAS_MAX_THREADS"
  printf 'use_thread=1\n'
  printf 'use_openmp=0\n'
  printf 'no_affinity=1\n'
  printf 'interface64=0\n'
  printf 'consistent_fpcsr=1\n'
  printf 'no_static=1\n'
  printf 'source_date_epoch=%s\n' "$SOURCE_DATE_EPOCH"
  printf 'installed_dylib=%s\n' "$(basename "$openblas_dylib")"
  printf 'installed_dylib_bytes=%s\n' "$openblas_bytes"
  printf 'installed_dylib_sha256=%s\n' "$openblas_sha256"
  printf 'clang=%s\n' "$clang_version"
  printf 'gfortran=%s\n' "$gfortran_version"
} > "$provenance_file"

printf 'openblas_prefix=%s\n' "$prefix"
printf 'openblas_dylib=%s\n' "$openblas_dylib"
printf 'openblas_dylib_bytes=%s\n' "$openblas_bytes"
printf 'openblas_provenance=%s\n' "$provenance_file"
