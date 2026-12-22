#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 WORK_DIR" >&2
  exit 2
fi

readonly WASM3_VERSION="0.5.0"
readonly WASM3_COMMIT="6b8bcb1e07bf26ebef09a7211b0a37a446eafd52"
readonly WASM3_ARCHIVE="wasm3-${WASM3_VERSION}.tar.gz"
readonly WASM3_SHA256="b778dd72ee2251f4fe9e2666ee3fe1c26f06f517c3ffce572416db067546536c"
readonly WASM3_URL="https://github.com/wasm3/wasm3/archive/refs/tags/v${WASM3_VERSION}.tar.gz"
readonly WABT_VERSION="1.0.42"
readonly WABT_ARCHIVE="wabt-${WABT_VERSION}-linux-x64.tar.gz"
readonly WABT_SHA256="84895407a6bbb80e918f33b16b2fb2206021c150b6bc9ff6f761263a745ab131"
readonly WABT_URL="https://github.com/WebAssembly/wabt/releases/download/${WABT_VERSION}/${WABT_ARCHIVE}"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
source "$script_dir/arch.sh"

if [[ "$COSMO_ARCH" != x86_64 || "$(uname -s)" != Linux ]]; then
  echo "the initial Wasm3 APE probe requires Linux x86_64" >&2
  exit 2
fi

work_dir="$(mkdir -p "$1" && cd "$1" && pwd)"
download_dir="$work_dir/download"
wasm3_source_dir="$work_dir/wasm3-source"
wabt_dir="$work_dir/wabt-${WABT_VERSION}"
toolchain_dir="${COSMOCC_TOOLCHAIN_DIR:-$work_dir/cosmocc}"
output_dir="$work_dir/out"
evidence_dir="$work_dir/evidence"
compiler="$toolchain_dir/bin/${COSMO_COMPILER_PREFIX}-cc"
objcopy="$toolchain_dir/bin/${COSMO_BINUTILS_PREFIX}-objcopy"

for required_file in "$compiler" "$objcopy"; do
  if [[ ! -x "$required_file" ]]; then
    echo "required Cosmopolitan toolchain executable is missing: $required_file" >&2
    exit 1
  fi
done

mkdir -p "$download_dir" "$wasm3_source_dir" "$wabt_dir" "$output_dir" "$evidence_dir"

wasm3_archive="$download_dir/$WASM3_ARCHIVE"
curl --fail --location --retry 5 --retry-all-errors \
  --output "$wasm3_archive" "$WASM3_URL"
printf '%s  %s\n' "$WASM3_SHA256" "$wasm3_archive" \
  | sha256sum --check --strict
tar -xzf "$wasm3_archive" -C "$wasm3_source_dir" --strip-components=1

wabt_archive="$download_dir/$WABT_ARCHIVE"
curl --fail --location --retry 5 --retry-all-errors \
  --output "$wabt_archive" "$WABT_URL"
printf '%s  %s\n' "$WABT_SHA256" "$wabt_archive" \
  | sha256sum --check --strict
tar -xzf "$wabt_archive" -C "$wabt_dir"
wat2wasm="$wabt_dir/wabt-${WABT_VERSION}/bin/wat2wasm"
if [[ ! -x "$wat2wasm" ]]; then
  echo "pinned WABT wat2wasm executable is missing: $wat2wasm" >&2
  exit 1
fi

module="$output_dir/cosmopolitan-extension-probe.wasm"
alternate_module="$output_dir/cosmopolitan-extension-probe-alt.wasm"
"$wat2wasm" "$repo_root/test/cosmopolitan_extension_probe.wat" -o "$module"
"$wat2wasm" "$repo_root/test/cosmopolitan_extension_probe_alt.wat" -o "$alternate_module"

linked_probe="$work_dir/cosmopolitan-wasm3-probe-${COSMO_ARCH}.dbg"
probe_ape="$output_dir/cosmopolitan-wasm3-probe.com"
"$compiler" -mcosmo -std=c99 -O2 \
  -Wno-int-to-pointer-cast -Wno-sign-compare \
  -I"$wasm3_source_dir/source" -I"$script_dir" \
  -o "$linked_probe" \
  "$script_dir/wasm3_extension_runtime.c" \
  "$script_dir/wasm3_probe.c" \
  "$wasm3_source_dir"/source/*.c \
  -lm
cosmo_emit_image "$objcopy" "$linked_probe" "$probe_ape"

probe_output="$(cosmo_run_ape "$toolchain_dir" "$probe_ape" "$module" 1)"
printf '%s\n' "$probe_output"
if [[ "$probe_output" != "WASM3_EXTENSION_PROBE=pass" ]]; then
  echo "Wasm3 probe failed to load and execute the primary module" >&2
  exit 1
fi

alternate_output="$(cosmo_run_ape "$toolchain_dir" "$probe_ape" "$alternate_module" 2)"
printf '%s\n' "$alternate_output"
if [[ "$alternate_output" != "WASM3_EXTENSION_PROBE=pass" ]]; then
  echo "Wasm3 probe failed to load and execute the alternate module" >&2
  exit 1
fi

chmod +x "$probe_ape"
(cd "$output_dir" && sha256sum \
  cosmopolitan-wasm3-probe.com \
  cosmopolitan-extension-probe.wasm \
  cosmopolitan-extension-probe-alt.wasm \
  > cosmopolitan-wasm3-probe.sha256)

{
  printf 'cosmopolitan_version=5.0.0\n'
  printf 'architecture=%s\n' "$COSMO_ARCH"
  printf 'wasm3_version=%s\n' "$WASM3_VERSION"
  printf 'wasm3_commit=%s\n' "$WASM3_COMMIT"
  printf 'wasm3_source_sha256=%s\n' "$WASM3_SHA256"
  printf 'wabt_version=%s\n' "$WABT_VERSION"
  printf 'wabt_archive_sha256=%s\n' "$WABT_SHA256"
  printf 'probe_ape_sha256=%s\n' "$(sha256sum "$probe_ape" | awk '{print $1}')"
  printf 'module_sha256=%s\n' "$(sha256sum "$module" | awk '{print $1}')"
  printf 'alternate_module_sha256=%s\n' "$(sha256sum "$alternate_module" | awk '{print $1}')"
  printf 'primary_output=%s\n' "$probe_output"
  printf 'alternate_output=%s\n' "$alternate_output"
} > "$evidence_dir/wasm3-probe-build.txt"

printf '%s\n' 'COSMOPOLITAN_WASM3_RUNTIME=dynamic-module-load-pass'
