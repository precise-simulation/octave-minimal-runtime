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
readonly F2C_SOURCE_ARCHIVE="f2c-src.tgz"
readonly F2C_SOURCE_SHA256="b2824a6f7b75ffe0193ce9ba55463191a7af7c2ffe10e371e372451e2b527e09"
readonly F2C_SOURCE_URL="https://www.netlib.org/f2c/src.tgz"
readonly LIBF2C_ARCHIVE="libf2c.zip"
readonly LIBF2C_SHA256="cc84253b47b5c036aa1d529332a6c218a39ff71c76974296262b03776f822695"
readonly LIBF2C_URL="https://www.netlib.org/f2c/libf2c.zip"
readonly FORT77_VERSION="1.18"
readonly FORT77_ARCHIVE="fort77-${FORT77_VERSION}.tar.gz"
readonly FORT77_SHA256="bfb3d054b92f97c63bdeb4bd31193824d8ab0469b47aed7d43ec5a66368e097d"
readonly FORT77_URL="https://www.ibiblio.org/pub/Linux/devel/lang/fortran/${FORT77_ARCHIVE}"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/arch.sh"
work_dir="$(mkdir -p "$1" && cd "$1" && pwd)"
download_dir="$work_dir/download"
toolchain_dir="${COSMOCC_TOOLCHAIN_DIR:-$work_dir/cosmocc}"
f2c_source_dir="$work_dir/f2c-source"
libf2c_source_dir="$work_dir/libf2c-source"
fort77_source_dir="$work_dir/fort77-source"
host_bin_dir="$work_dir/host-bin"
target_prefix="$work_dir/target"
output_dir="$work_dir/out"
evidence_dir="$work_dir/evidence"

for command_name in ar cc curl file make perl python3 ranlib sha256sum tar unzip; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "required command is missing: $command_name" >&2
    exit 1
  }
done

rm -rf "$download_dir" "$f2c_source_dir" \
  "$libf2c_source_dir" "$fort77_source_dir" "$host_bin_dir" \
  "$target_prefix" "$output_dir" "$evidence_dir"
if [[ -z "${COSMOCC_TOOLCHAIN_DIR:-}" ]]; then
  rm -rf "$toolchain_dir"
fi
mkdir -p "$download_dir" "$toolchain_dir" "$f2c_source_dir" \
  "$libf2c_source_dir" "$fort77_source_dir" "$host_bin_dir" \
  "$target_prefix/include" "$target_prefix/lib" "$output_dir" "$evidence_dir"

download_and_verify ()
{
  local url="$1"
  local sha256="$2"
  local destination="$3"

  curl --fail --location --retry 5 --retry-all-errors \
    --output "$destination" "$url"
  printf '%s  %s\n' "$sha256" "$destination" | sha256sum --check --strict
}

if [[ -z "${COSMOCC_TOOLCHAIN_DIR:-}" ]]; then
  cosmocc_archive="$download_dir/$COSMOCC_ARCHIVE"
  download_and_verify "$COSMOCC_URL" "$COSMOCC_SHA256" "$cosmocc_archive"
  unzip -q "$cosmocc_archive" -d "$toolchain_dir"
fi

compiler="$toolchain_dir/bin/${COSMO_COMPILER_PREFIX}-cc"
objcopy="$toolchain_dir/bin/${COSMO_BINUTILS_PREFIX}-objcopy"
for required_file in "$compiler" "$objcopy"; do
  if [[ ! -x "$required_file" ]]; then
    echo "expected Cosmopolitan toolchain executable is missing: $required_file" >&2
    exit 1
  fi
done

f2c_archive="$download_dir/$F2C_SOURCE_ARCHIVE"
download_and_verify "$F2C_SOURCE_URL" "$F2C_SOURCE_SHA256" "$f2c_archive"
tar -xzf "$f2c_archive" -C "$f2c_source_dir"
f2c_build_dir="$(find "$f2c_source_dir" -mindepth 1 -maxdepth 1 -type d -print -quit)"
if [[ -z "$f2c_build_dir" || ! -f "$f2c_build_dir/makefile.u" ]]; then
  echo "unable to locate extracted f2c source directory" >&2
  exit 1
fi
make -C "$f2c_build_dir" -f makefile.u -j2 CC=cc CFLAGS=-O2 f2c
cp "$f2c_build_dir/f2c" "$host_bin_dir/f2c"

libf2c_archive="$download_dir/$LIBF2C_ARCHIVE"
download_and_verify "$LIBF2C_URL" "$LIBF2C_SHA256" "$libf2c_archive"
unzip -q "$libf2c_archive" -d "$libf2c_source_dir"

cp "$libf2c_source_dir/f2c.h0" "$libf2c_source_dir/f2c.h"
cp "$libf2c_source_dir/signal1.h0" "$libf2c_source_dir/signal1.h"
cp "$libf2c_source_dir/sysdep1.h0" "$libf2c_source_dir/sysdep1.h"
cp "$libf2c_source_dir/fio.h0" "$libf2c_source_dir/fio.h"

python3 - "$libf2c_source_dir/f2c.h" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
replacements = {
    "typedef long int integer;": "typedef int integer;",
    "typedef unsigned long int uinteger;": "typedef unsigned int uinteger;",
    "typedef long int logical;": "typedef int logical;",
    "typedef long int flag;": "typedef int flag;",
    "typedef long int ftnlen;": "typedef int ftnlen;",
    "typedef long int ftnint;": "typedef int ftnint;",
}
for old, new in replacements.items():
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"expected one f2c.h declaration '{old}', found {count}")
    text = text.replace(old, new)
path.write_text(text, encoding="utf-8")
PY

python3 - "$libf2c_source_dir/makefile.u" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
lines = path.read_text(encoding="utf-8").splitlines()
filtered = []
for line in lines:
    if line.startswith("\tld -r -x -o $*.xxx $*.o"):
        continue
    if line.startswith("\tmv $*.xxx $*.o"):
        continue
    filtered.append(line)
path.write_text("\n".join(filtered) + "\n", encoding="utf-8")
PY

make -C "$libf2c_source_dir" -f makefile.u -j2 \
  "CC=$compiler" \
  "CFLAGS=-O2 -DNON_UNIX_STDIO" \
  libf2c.a

cp "$libf2c_source_dir/f2c.h" "$target_prefix/include/f2c.h"
cp "$libf2c_source_dir/libf2c.a" "$target_prefix/lib/libf2c.a"

fort77_archive="$download_dir/$FORT77_ARCHIVE"
download_and_verify "$FORT77_URL" "$FORT77_SHA256" "$fort77_archive"
tar -xzf "$fort77_archive" -C "$fort77_source_dir" --strip-components=1
cp "$fort77_source_dir/fort77" "$host_bin_dir/fort77"
chmod +x "$host_bin_dir/f2c" "$host_bin_dir/fort77"

export LC_ALL=C
export SOURCE_DATE_EPOCH=0
export PATH="$host_bin_dir:$PATH"
export CC="$compiler"
export CPATH="$target_prefix/include${CPATH:+:$CPATH}"
export LIBRARY_PATH="$target_prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"

fortran_object="$work_dir/f2c-probe.o"
"$host_bin_dir/fort77" -O2 -c -o "$fortran_object" "$script_dir/f2c_probe.f"

linked_executable="$work_dir/f2c-probe.dbg"
ape_executable="$output_dir/f2c-probe.com"
"$compiler" -Os -mtiny "$script_dir/f2c_probe.c" "$fortran_object" \
  "$target_prefix/lib/libf2c.a" -lm -o "$linked_executable"
"$objcopy" -S -O binary "$linked_executable" "$ape_executable"
chmod +x "$ape_executable"

linux_output="$(cosmo_run_ape "$toolchain_dir" "$ape_executable")"
printf '%s\n' "$linux_output"
if [[ "$linux_output" != "COSMOPOLITAN_F2C=pass" ]]; then
  echo "unexpected f2c probe output: $linux_output" >&2
  exit 1
fi

sha256sum "$ape_executable" > "$output_dir/f2c-probe.com.sha256"

integration_dir="$output_dir/integration"
mkdir -p "$integration_dir/host-bin" "$integration_dir/target/include" \
  "$integration_dir/target/lib"
cp "$host_bin_dir/f2c" "$integration_dir/host-bin/f2c"
cp "$host_bin_dir/fort77" "$integration_dir/host-bin/fort77"
cp "$target_prefix/include/f2c.h" "$integration_dir/target/include/f2c.h"
cp "$target_prefix/lib/libf2c.a" "$integration_dir/target/lib/libf2c.a"
(
  cd "$integration_dir"
  sha256sum host-bin/f2c host-bin/fort77 target/include/f2c.h \
    target/lib/libf2c.a > SHA256SUMS
)

{
  printf 'cosmopolitan_version=%s\n' "$COSMOPOLITAN_VERSION"
  printf 'architecture=%s\n' "$COSMO_ARCH"
  printf 'f2c_source_sha256=%s\n' "$F2C_SOURCE_SHA256"
  printf 'libf2c_source_sha256=%s\n' "$LIBF2C_SHA256"
  printf 'fort77_version=%s\n' "$FORT77_VERSION"
  printf 'fort77_source_sha256=%s\n' "$FORT77_SHA256"
  printf 'libf2c_sha256=%s\n' "$(sha256sum "$target_prefix/lib/libf2c.a" | awk '{print $1}')"
  printf 'probe_sha256=%s\n' "$(sha256sum "$ape_executable" | awk '{print $1}')"
  printf 'host_f2c=%s\n' "$($host_bin_dir/f2c 2>&1 </dev/null | sed -n '1p' || true)"
  printf 'compiler=%s\n' "$($compiler --version | sed -n '1p')"
} > "$evidence_dir/f2c-probe.txt"

file "$host_bin_dir/f2c" "$target_prefix/lib/libf2c.a" "$fortran_object" \
  "$ape_executable" > "$evidence_dir/f2c-file.txt"
printf '%s\n' "$linux_output" > "$evidence_dir/f2c-linux-run.txt"

cat "$evidence_dir/f2c-probe.txt"
cat "$evidence_dir/f2c-file.txt"
