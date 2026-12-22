#!/usr/bin/env bash
set -euo pipefail
ulimit -c 0 || true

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
if [[ $import_status -eq 139 ]]; then
  grep -Fq 'COSMO_DLOPEN_PROBE:load-begin' <<< "$import_output" || {
    echo "the importing DSO crashed before entering the dlopen probe" >&2
    exit 1
  }
  if grep -Fq 'COSMO_DLOPEN_PROBE:load-succeeded' <<< "$import_output"; then
    echo "the RTLD_NOW import probe crashed after dlopen unexpectedly succeeded" >&2
    exit 1
  fi
  import_result="segfault-during-dlopen"
else
  grep -Fq 'COSMO_DLOPEN_PROBE:load-failed:' <<< "$import_output" || {
    echo "the importing DSO did not return a loader error" >&2
    exit 1
  }
  grep -Fq 'ape_exported_value' <<< "$import_output" || {
    echo "the importing DSO failed for a reason other than its unresolved APE symbol" >&2
    exit 1
  }
  import_result="clean-unresolved-symbol-rejection"
fi

set +e
lazy_output="$(cd "$output_dir" && ./cosmo-dlopen-probe.com ./libimports-executable.so lazy-call 2>&1)"
lazy_status=$?
set -e
printf '%s\n' "$lazy_output"
printf 'COSMO_DLOPEN_PROBE:lazy-exit-status=%s\n' "$lazy_status"
if [[ $lazy_status -eq 0 ]]; then
  echo "unexpectedly called a host DSO that imports an APE executable symbol" >&2
  exit 1
elif [[ $lazy_status -eq 139 ]]; then
  if grep -Fq 'COSMO_DLOPEN_PROBE:call-begin' <<< "$lazy_output"; then
    lazy_result="segfault-on-unresolved-call"
  elif grep -Fq 'COSMO_DLOPEN_PROBE:load-begin' <<< "$lazy_output" \
      && ! grep -Fq 'COSMO_DLOPEN_PROBE:load-succeeded' <<< "$lazy_output"; then
    lazy_result="segfault-during-lazy-dlopen"
  else
    echo "the RTLD_LAZY import probe crashed at an unexpected loader stage" >&2
    exit 1
  fi
else
  grep -Fq 'ape_exported_value' <<< "$lazy_output" || {
    echo "the RTLD_LAZY import probe failed for an unrelated reason" >&2
    exit 1
  }
  lazy_result="clean-unresolved-symbol-rejection"
fi

printf 'COSMO_DLOPEN_SYMBOL_RESOLUTION=self-contained-pass executable-import=%s lazy-import=%s\n' \
  "$import_result" "$lazy_result"

"$compiler" -mcosmo -O2 \
  -o "$output_dir/cosmopolitan-extension-worker.com" \
  "$script_dir/extension-worker.c"
chmod +x "$output_dir/cosmopolitan-extension-worker.com"
sha256sum "$output_dir/cosmopolitan-extension-worker.com" \
  > "$output_dir/cosmopolitan-extension-worker.com.sha256"

worker_output="$(printf '%s\n' \
  'REQ 1 ADD_ONE 41' \
  'REQ 2 ADD_ONE not-a-number' \
  'REQ 3 ADD_ONE 4.9406564584124654e-324' \
  'REQ 4 IDENTITY 4.9406564584124654e-324' \
  'REQ 5 NOT_A_REAL_OPERATION 41' \
  'REQ 6 ADD_ONE_ARRAY 6 1 2 3 4 5 6' \
  'REQ 7 ADD_ONE_ARRAY 9 1 2 3 4 5 6 7 8 9' \
  'REQ 8 ADD_ONE 41' \
  'EXIT 0' \
  | "$output_dir/cosmopolitan-extension-worker.com" --rpc-worker)"
printf '%s\n' "$worker_output"
expected_worker_output=$'READY 1\nRES 1 42\nERR 2 BAD_VALUE\nRES 3 1\nRES 4 4.9406564584124654e-324\nERR 5 UNKNOWN_OPERATION\nRES 6 6 2 3 4 5 6 7\nERR 7 ARRAY_TOO_LARGE\nRES 8 42\nBYE 0'

crlf_output="$(printf 'REQ 9 ADD_ONE 41\r\nREQ 10 ADD_ONE 41\rJUNK\nEXIT 0\n' \
  | "$output_dir/cosmopolitan-extension-worker.com" --rpc-worker)"
expected_crlf_output=$'READY 1\nRES 9 42\nERR 0 BAD_FRAME\nBYE 0'
if [[ "$crlf_output" != "$expected_crlf_output" ]]; then
  echo "portable extension worker did not enforce strict CR/LF framing" >&2
  printf '%s\n' "$crlf_output" >&2
  exit 1
fi

nul_output="$(printf 'REQ 11 ADD_ONE 41\0JUNK\nEXIT 0\n' \
  | "$output_dir/cosmopolitan-extension-worker.com" --rpc-worker)"
expected_nul_output=$'READY 1\nERR 0 BAD_FRAME\nBYE 0'
if [[ "$nul_output" != "$expected_nul_output" ]]; then
  echo "portable extension worker accepted an embedded NUL byte" >&2
  printf '%s\n' "$nul_output" >&2
  exit 1
fi
if [[ "$worker_output" != "$expected_worker_output" ]]; then
  echo "portable extension worker returned an unexpected protocol transcript" >&2
  exit 1
fi
printf '%s\n' 'COSMOPOLITAN_EXTENSION_WORKER=protocol-pass'

set +e
truncated_output="$(printf '%s' 'REQ 3 ADD_ONE 9' \
  | "$output_dir/cosmopolitan-extension-worker.com" --rpc-worker 2>&1)"
truncated_status=$?
set -e
if [[ $truncated_status -ne 3 ]] \
    || ! grep -Fxq 'ERR 0 UNTERMINATED_FRAME' <<< "$truncated_output"; then
  echo "portable extension worker accepted an unterminated request frame" >&2
  printf '%s\n' "$truncated_output" >&2
  exit 1
fi

{
  printf 'cosmopolitan_version=%s\n' "$COSMOPOLITAN_VERSION"
  printf 'cosmopolitan_commit=%s\n' "$COSMOPOLITAN_COMMIT"
  printf 'architecture=%s\n' "$COSMO_ARCH"
  printf 'build_host=%s\n' "$(uname -a)"
  printf 'rtld_now_import_result=%s\n' "$import_result"
  printf 'rtld_lazy_import_result=%s\n' "$lazy_result"
  sha256sum \
    "$output_dir/cosmo-dlopen-probe.com" \
    "$output_dir/libself-contained.so" \
    "$output_dir/libimports-executable.so" \
    "$output_dir/cosmopolitan-extension-worker.com" \
    "$undefined_symbols"
} > "$evidence_dir/dlopen-probe-build.txt"
