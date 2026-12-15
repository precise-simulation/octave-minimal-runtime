#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 WORK_DIR" >&2
  exit 2
fi

readonly COSMOPOLITAN_VERSION="5.0.0"
readonly COSMOCC_ARCHIVE="cosmocc-${COSMOPOLITAN_VERSION}.zip"
readonly COSMOCC_SHA256="a452a98100902479a8f36eda9c2b5f99556784127799609b01bb4cffc345efe0"
readonly COSMOCC_URL="https://github.com/jart/cosmopolitan/releases/download/${COSMOPOLITAN_VERSION}/${COSMOCC_ARCHIVE}"
readonly EXPECTED_OPENBLAS_VERSION="0.3.34"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/arch.sh"
repo_root="$(cd "$script_dir/../.." && pwd)"
lock_file="$repo_root/util/manylinux-deps.lock"
work_dir="$(mkdir -p "$1" && cd "$1" && pwd)"
download_dir="$work_dir/download"
toolchain_dir="$work_dir/cosmocc"
source_dir="$work_dir/openblas-source"
output_dir="$work_dir/out"
evidence_dir="$work_dir/evidence"
archive="$download_dir/$COSMOCC_ARCHIVE"

for command_name in awk cc curl file find grep make nm python3 sha256sum tar unzip; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "required command is missing: $command_name" >&2
    exit 1
  }
done

lock_line="$(
  awk -F '\t' '
    $1 == "openblas" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r dependency_name dependency_version dependency_archive dependency_sha256 dependency_url <<<"$lock_line"
if [[ "$dependency_name" != openblas || "$dependency_version" != "$EXPECTED_OPENBLAS_VERSION" ]]; then
  echo "expected openblas $EXPECTED_OPENBLAS_VERSION in $lock_file" >&2
  exit 1
fi

rm -rf "$download_dir" "$toolchain_dir" "$source_dir" "$output_dir" "$evidence_dir"
mkdir -p "$download_dir" "$toolchain_dir" "$source_dir" "$output_dir" "$evidence_dir"

curl --fail --location --retry 5 --retry-all-errors --output "$archive" "$COSMOCC_URL"
printf '%s  %s\n' "$COSMOCC_SHA256" "$archive" | sha256sum --check --strict
unzip -q "$archive" -d "$toolchain_dir"

compiler="$toolchain_dir/bin/${COSMO_COMPILER_PREFIX}-cc"
objcopy="$toolchain_dir/bin/${COSMO_BINUTILS_PREFIX}-objcopy"
for required_file in "$compiler" "$objcopy"; do
  if [[ ! -x "$required_file" ]]; then
    echo "expected Cosmopolitan toolchain executable is missing: $required_file" >&2
    exit 1
  fi
done

openblas_archive="$download_dir/$dependency_archive"
curl --fail --location --retry 5 --retry-all-errors --output "$openblas_archive" "$dependency_url"
printf '%s  %s\n' "$dependency_sha256" "$openblas_archive" | sha256sum --check --strict
tar -xzf "$openblas_archive" -C "$source_dir" --strip-components=1
python3 - "$source_dir/driver/others/memory.c" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
old = "#ifndef NO_SYSV_IPC\n#include <sys/shm.h>\n#endif\n#include <sys/ipc.h>"
new = "#ifndef NO_SYSV_IPC\n#include <sys/shm.h>\n#include <sys/ipc.h>\n#endif"
count = text.count(old)
if count != 2:
    raise SystemExit(f"expected two SysV IPC include blocks, found {count}")
path.write_text(text.replace(old, new), encoding="utf-8")
PY
python3 - "$source_dir/common_linux.h" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
lines = path.read_text(encoding="utf-8").splitlines()
replacements = {
    "#if defined (__LSB_VERSION__) || defined(ARCH_ZARCH) || defined(__PIZLONATOR_WAS_HERE__)":
        "#if defined (__LSB_VERSION__) || defined(ARCH_ZARCH) || defined(__PIZLONATOR_WAS_HERE__) || defined(NO_NUMA_SYSCALLS)",
    "#if defined (__LSB_VERSION__) || defined(ARCH_ZARCH)":
        "#if defined (__LSB_VERSION__) || defined(ARCH_ZARCH) || defined(NO_NUMA_SYSCALLS)",
}
for old, new in replacements.items():
    count = lines.count(old)
    if count != 1:
        raise SystemExit(f"expected one OpenBLAS NUMA guard '{old}', found {count}")
    lines[lines.index(old)] = new
path.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY

export LC_ALL=C
export SOURCE_DATE_EPOCH=0

jobs="${COSMO_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf '2')}"
build_options=(
  "CC=$compiler"
  HOSTCC=cc
  "COMMON_OPT=-O2 -DNO_SYSV_IPC -DNO_NUMA_SYSCALLS"
  BINARY=64
  "TARGET=$COSMO_OPENBLAS_TARGET"
  DYNAMIC_ARCH=0
  NOFORTRAN=1
  NO_SHARED=1
  NO_WARMUP=1
  USE_THREAD=0
  USE_OPENMP=0
  NUM_THREADS=1
  NO_AFFINITY=1
  INTERFACE64=0
)

make -C "$source_dir" -j"$jobs" "${build_options[@]}" libs
# The normal OpenBLAS `libs` target only adds its small optimized LAPACK
# subset.  With NOFORTRAN=1 the pinned release also ships a full, pre-generated
# f2c C translation under lapack-netlib; build that target explicitly so the
# archive exposes the complete LAPACK ABI that Octave configures against.
make -C "$source_dir" -j"$jobs" "${build_options[@]}" netlib

openblas_library="$(find "$source_dir" -maxdepth 2 -type f -name 'libopenblas*.a' -print -quit)"
if [[ -z "$openblas_library" || ! -f "$openblas_library" ]]; then
  echo "OpenBLAS static library was not produced" >&2
  exit 1
fi

nm -g --defined-only "$openblas_library" > "$evidence_dir/openblas-defined-symbols.txt"
nm -u "$openblas_library" > "$evidence_dir/openblas-undefined-symbols.txt"

blas_linked="$work_dir/openblas-blas-probe.dbg"
blas_ape="$output_dir/openblas-blas-probe.com"
"$compiler" -Os -mtiny -I"$source_dir" \
  -DNO_SYSV_IPC -DNO_NUMA_SYSCALLS -DNO_AFFINITY -DNO_WARMUP \
  "$script_dir/openblas_blas_probe.c" "$openblas_library" -lm \
  -o "$blas_linked"
"$objcopy" -S -O binary "$blas_linked" "$blas_ape"
chmod +x "$blas_ape"

blas_output="$(cosmo_run_ape "$toolchain_dir" "$blas_ape")"
printf '%s\n' "$blas_output"
if [[ "$blas_output" != "COSMOPOLITAN_OPENBLAS_BLAS=pass" ]]; then
  echo "unexpected OpenBLAS BLAS probe output: $blas_output" >&2
  exit 1
fi

for required_symbol in dgesv_ cheev_ ilaenv_; do
  if ! grep -Eq "[[:space:]]${required_symbol}$" "$evidence_dir/openblas-defined-symbols.txt"; then
    echo "required OpenBLAS C-LAPACK symbol is missing: $required_symbol" >&2
    exit 1
  fi
done

lapack_linked="$work_dir/openblas-lapack-probe.dbg"
lapack_ape="$output_dir/openblas-lapack-probe.com"
"$compiler" -Os -mtiny "$script_dir/openblas_lapack_probe.c" \
  "$openblas_library" -lm -o "$lapack_linked"
"$objcopy" -S -O binary "$lapack_linked" "$lapack_ape"
chmod +x "$lapack_ape"
lapack_output="$(cosmo_run_ape "$toolchain_dir" "$lapack_ape")"
printf '%s\n' "$lapack_output"
if [[ "$lapack_output" != "COSMOPOLITAN_OPENBLAS_LAPACK=pass" ]]; then
  echo "unexpected OpenBLAS LAPACK probe output: $lapack_output" >&2
  exit 1
fi

sha256sum "$blas_ape" > "$output_dir/openblas-blas-probe.com.sha256"
sha256sum "$output_dir/openblas-lapack-probe.com" > "$output_dir/openblas-lapack-probe.com.sha256"
mkdir -p "$output_dir/integration"
cp "$openblas_library" "$output_dir/integration/libopenblas.a"
(
  cd "$output_dir/integration"
  sha256sum libopenblas.a > libopenblas.a.sha256
)

{
  printf 'name=%s\n' "$dependency_name"
  printf 'version=%s\n' "$dependency_version"
  printf 'architecture=%s\n' "$COSMO_ARCH"
  printf 'source_sha256=%s\n' "$dependency_sha256"
  printf 'source_url=%s\n' "$dependency_url"
  printf 'build_options=%s\n' "${build_options[*]}"
  printf 'static_library=%s\n' "$(basename "$openblas_library")"
  printf 'static_library_sha256=%s\n' "$(sha256sum "$openblas_library" | awk '{print $1}')"
  printf 'blas_probe_sha256=%s\n' "$(sha256sum "$blas_ape" | awk '{print $1}')"
  printf 'lapack_dgesv=pass\n'
  printf 'lapack_cheev=pass\n'
  printf 'lapack_ilaenv_f2c_charlen=pass\n'
  printf 'compiler=%s\n' "$($compiler --version | sed -n '1p')"
} > "$evidence_dir/openblas-probe.txt"

file "$openblas_library" "$blas_ape" > "$evidence_dir/openblas-file.txt"
printf '%s\n' "$blas_output" > "$evidence_dir/openblas-linux-run.txt"

cat "$evidence_dir/openblas-probe.txt"
cat "$evidence_dir/openblas-file.txt"
