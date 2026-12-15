#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 WORK_DIR" >&2
  exit 2
fi

readonly COSMOPOLITAN_VERSION="5.0.0"
readonly COSMOPOLITAN_COMMIT="a520dc7b7eab5cda8fbd7eb6245d66cf59005b13"
readonly COSMOCC_ARCHIVE="cosmocc-${COSMOPOLITAN_VERSION}.zip"
readonly COSMOCC_SHA256="a452a98100902479a8f36eda9c2b5f99556784127799609b01bb4cffc345efe0"
readonly COSMOCC_URL="https://github.com/jart/cosmopolitan/releases/download/${COSMOPOLITAN_VERSION}/${COSMOCC_ARCHIVE}"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/arch.sh"
source_file="$script_dir/hello.c"
work_dir="$(mkdir -p "$1" && cd "$1" && pwd)"
download_dir="$work_dir/download"
toolchain_dir="$work_dir/cosmocc"
build_dir="$work_dir/build"
output_dir="$work_dir/out"
evidence_dir="$work_dir/evidence"
archive="$download_dir/$COSMOCC_ARCHIVE"
linked_executable="$build_dir/hello-${COSMO_ARCH}.dbg"
ape_executable="$output_dir/hello-${COSMO_ARCH}.com"

rm -rf "$download_dir" "$toolchain_dir" "$build_dir" "$output_dir" "$evidence_dir"
mkdir -p "$download_dir" "$toolchain_dir" "$build_dir" "$output_dir" "$evidence_dir"

curl \
  --fail \
  --location \
  --retry 5 \
  --retry-all-errors \
  --output "$archive" \
  "$COSMOCC_URL"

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

export LC_ALL=C
export SOURCE_DATE_EPOCH=0

"$compiler" -Os -mtiny -U__DATE__ -U__TIME__ -o "$linked_executable" "$source_file"
"$objcopy" -S -O binary "$linked_executable" "$ape_executable"
chmod +x "$ape_executable"

linux_output="$(cosmo_run_ape "$toolchain_dir" "$ape_executable")"
printf '%s\n' "$linux_output"
if [[ "$linux_output" != "COSMOPOLITAN_HELLO=pass" ]]; then
  echo "unexpected Cosmopolitan hello output: $linux_output" >&2
  exit 1
fi

sha256sum "$ape_executable" > "$ape_executable.sha256"

{
  printf 'cosmopolitan_version=%s\n' "$COSMOPOLITAN_VERSION"
  printf 'cosmopolitan_commit=%s\n' "$COSMOPOLITAN_COMMIT"
  printf 'architecture=%s\n' "$COSMO_ARCH"
  printf 'cosmocc_url=%s\n' "$COSMOCC_URL"
  printf 'cosmocc_sha256=%s\n' "$COSMOCC_SHA256"
  printf 'source_sha256=%s\n' "$(sha256sum "$source_file" | awk '{print $1}')"
  printf 'ape_sha256=%s\n' "$(sha256sum "$ape_executable" | awk '{print $1}')"
  printf 'ape_size=%s\n' "$(wc -c < "$ape_executable" | tr -d ' ')"
  printf 'build_host=%s\n' "$(uname -a)"
  printf 'compiler_version_begin\n'
  "$compiler" --version
  printf 'compiler_version_end\n'
} > "$evidence_dir/hello-build.txt"

file "$ape_executable" > "$evidence_dir/hello-file.txt"
if [[ "$COSMO_ARCH" == aarch64 ]]; then
  find "$toolchain_dir/bin" -maxdepth 1 -type f -name 'ape*' -print \
    > "$evidence_dir/ape-loader-files.txt"
fi
printf '%s\n' "$linux_output" > "$evidence_dir/linux-run.txt"

cat "$evidence_dir/hello-build.txt"
cat "$evidence_dir/hello-file.txt"
