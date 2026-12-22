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

if [[ "$COSMO_ARCH" != x86_64 || "$(uname -s)" != Linux ]]; then
  echo "the initial cosmo_dlopen symbol-resolution probe requires Linux x86_64" >&2
  exit 2
fi

host_cc="${HOST_CC:-cc}"
host_nm="${HOST_NM:-nm}"
work_dir="$(mkdir -p "$1" && cd "$1" && pwd)"
download_dir="$work_dir/download"
toolchain_dir="${COSMOCC_TOOLCHAIN_DIR:-$work_dir/cosmocc}"
output_dir="$work_dir/out"
evidence_dir="$work_dir/evidence"
mkdir -p "$download_dir" "$output_dir" "$evidence_dir"

if [[ -z "${COSMOCC_TOOLCHAIN_DIR:-}" ]]; then
  archive="$download_dir/$COSMOCC_ARCHIVE"
  curl --fail --location --retry 5 --retry-all-errors \
    --output "$archive" "$COSMOCC_URL"
  printf '%s  %s\n' "$COSMOCC_SHA256" "$archive" \
    | sha256sum --check --strict
  mkdir -p "$toolchain_dir"
  unzip -q "$archive" -d "$toolchain_dir"
fi

compiler="$toolchain_dir/bin/${COSMO_COMPILER_PREFIX}-cc"

for command_name in "$compiler" "$host_cc" "$host_nm"; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "required compiler is missing: $command_name" >&2
    exit 1
  }
done

"$host_cc" -O2 -fPIC -shared \
  -Wl,-soname,libself-contained.so \
  -o "$output_dir/libself-contained.so" \
  "$script_dir/dlopen-probe/self-contained.c"

"$host_cc" -O2 -fPIC -shared \
  -Wl,-soname,libimports-executable.so \
  -o "$output_dir/libimports-executable.so" \
  "$script_dir/dlopen-probe/imports-executable.c"

undefined_symbols="$output_dir/libimports-executable.undefined-symbols.txt"
"$host_nm" -D --undefined-only "$output_dir/libimports-executable.so" \
  > "$undefined_symbols"
grep -Eq '[[:space:]]U[[:space:]]+ape_exported_value$' "$undefined_symbols" || {
  echo "importing DSO does not contain the expected unresolved APE symbol" >&2
  cat "$undefined_symbols" >&2
  exit 1
}

# -rdynamic is intentional: give the host loader the strongest reasonable
# opportunity to resolve a DSO import from the APE's executable symbol table.
"$compiler" -mcosmo -rdynamic -O2 \
  -o "$output_dir/cosmo-dlopen-probe.com" \
  "$script_dir/dlopen-probe/main.c"

self_output="$(cd "$output_dir" && ./cosmo-dlopen-probe.com ./libself-contained.so call 2>&1)"
printf '%s\n' "$self_output"
grep -Fxq 'COSMO_DLOPEN_PROBE:value=23' <<< "$self_output" || {
  echo "self-contained host DSO did not load and execute" >&2
  exit 1
}

set +e
import_output="$(cd "$output_dir" && ./cosmo-dlopen-probe.com ./libimports-executable.so load-only 2>&1)"
import_status=$?
set -e
printf '%s\n' "$import_output"
printf 'COSMO_DLOPEN_PROBE:import-exit-status=%s\n' "$import_status"
if [[ $import_status -eq 0 ]]; then
  echo "unexpectedly resolved a host DSO import from the APE executable" >&2
  exit 1
fi
grep -Fq 'COSMO_DLOPEN_PROBE:load-failed:' <<< "$import_output" || {
  echo "the importing DSO did not fail cleanly during the dlopen step" >&2
  exit 1
}
grep -Fq 'ape_exported_value' <<< "$import_output" || {
  echo "the importing DSO failed for a reason other than its unresolved APE symbol" >&2
  exit 1
}

printf '%s\n' 'COSMO_DLOPEN_SYMBOL_RESOLUTION=self-contained-pass executable-import-rejected'

{
  printf 'cosmopolitan_version=%s\n' "$COSMOPOLITAN_VERSION"
  printf 'cosmopolitan_commit=%s\n' "$COSMOPOLITAN_COMMIT"
  printf 'architecture=%s\n' "$COSMO_ARCH"
  printf 'build_host=%s\n' "$(uname -a)"
  sha256sum \
    "$output_dir/cosmo-dlopen-probe.com" \
    "$output_dir/libself-contained.so" \
    "$output_dir/libimports-executable.so" \
    "$undefined_symbols"
} > "$evidence_dir/dlopen-probe-build.txt"
