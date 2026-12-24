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

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
compiler="${CC:-cc}"

host_os="$(uname -s)"
host_arch="$(uname -m)"
case "$host_os/$host_arch" in
  Linux/x86_64)
    wabt_platform="linux-x64"
    wabt_sha256="84895407a6bbb80e918f33b16b2fb2206021c150b6bc9ff6f761263a745ab131"
    ;;
  Linux/aarch64|Linux/arm64)
    wabt_platform="linux-arm64"
    wabt_sha256="a7632c1cc66f70886441842ecf5a2ffa91a98c79e026059458451234ad013ea8"
    ;;
  Darwin/arm64)
    wabt_platform="macos-arm64"
    wabt_sha256="3f654779b436c628db3ca4323c51538815f5fbc887a6d5f3bb1c18d36281e240"
    ;;
  MINGW64_NT*/x86_64|MSYS_NT*/x86_64)
    wabt_platform="windows-x64"
    wabt_sha256="62f1eb2b51aa57cf0f0b8ba333bf2c72a049930aa9c5de01dcad271c4fe48c88"
    compiler="${CC:-gcc}"
    ;;
  *)
    echo "unsupported Wasm3 probe host: $host_os/$host_arch" >&2
    exit 2
    ;;
esac
command -v "$compiler" >/dev/null 2>&1 || {
  echo "native C compiler not found: $compiler" >&2
  exit 1
}

work_dir="$(mkdir -p "$1" && cd "$1" && pwd)"
download_dir="$work_dir/download"
wasm3_source_dir="$work_dir/wasm3-source"
wabt_dir="$work_dir/wabt-${WABT_VERSION}"
output_dir="$work_dir/out"
evidence_dir="$work_dir/evidence"
mkdir -p "$download_dir" "$wasm3_source_dir" "$wabt_dir" "$output_dir" "$evidence_dir"

wasm3_archive="$download_dir/$WASM3_ARCHIVE"
curl --fail --location --retry 5 --retry-all-errors --output "$wasm3_archive" "$WASM3_URL"
printf '%s  %s\n' "$WASM3_SHA256" "$wasm3_archive" | sha256sum --check --strict
tar -xzf "$wasm3_archive" -C "$wasm3_source_dir" --strip-components=1

# Wasm3 0.5.0 exposes m3_Yield at every interpreter dispatch. Route its weak
# default hook through the host's per-thread instruction-budget counter.
core_source="$wasm3_source_dir/source/m3_core.c"
awk '
  $0 == "M3_WEAK" && ! declared {
    print "M3Result wasm3_fuel_check (void);"
    declared = 1
    in_yield = 1
    print
    next
  }
  in_yield && $0 == "    return m3Err_none;" {
    print "    return wasm3_fuel_check ();"
    patched = 1
    in_yield = 0
    next
  }
  in_yield && $0 == "}" { in_yield = 0 }
  { print }
  END { if (! declared || ! patched) exit 1 }
' "$core_source" > "$core_source.tmp" && mv "$core_source.tmp" "$core_source"

exec_defs="$wasm3_source_dir/source/m3_exec_defs.h"
awk '
  $0 == "typedef m3ret_t (vectorcall * IM3Operation) (d_m3OpSig);" {
    print
    print "static inline m3ret_t vectorcall m3_ExecuteNextOpWithFuel (d_m3OpSig)"
    print "{"
    print "    m3ret_t trap = m3_Yield ();"
    print "    if (trap) return trap;"
    print "    return ((IM3Operation)(* _pc))(_pc + 1, d_m3OpArgs);"
    print "}"
    inserted = 1
    next
  }
  /^#define nextOpImpl\(\)/ {
    print "#define nextOpImpl() m3_ExecuteNextOpWithFuel (d_m3OpAllArgs)"
    next_op = 1
    next
  }
  /^#define jumpOpImpl\(PC\)/ {
    print "#define jumpOpImpl(PC) m3_ExecuteNextOpWithFuel ((pc_t)(PC), d_m3OpArgs)"
    jump_op = 1
    next
  }
  { print }
  END { if (! inserted || ! next_op || ! jump_op) exit 1 }
' "$exec_defs" > "$exec_defs.tmp" && mv "$exec_defs.tmp" "$exec_defs"

exec_header="$wasm3_source_dir/source/m3_exec.h"
awk '
  /m3ret_t possible_trap = m3_Yield \(\);/ { skip_next = 1; removed = 1; next }
  skip_next { skip_next = 0; next }
  { print }
  END { if (! removed) exit 1 }
' "$exec_header" > "$exec_header.tmp" && mv "$exec_header.tmp" "$exec_header"

# Wasm3 0.5.0 accidentally treats start-function index zero as "no start".
# The parser uses -1 as the absent sentinel, so test the actual sentinel.
env_source="$wasm3_source_dir/source/m3_env.c"
awk '
  $0 == "        if (function->module->startFunction)" {
    print "        if (function->module->startFunction >= 0)"
    patched = 1
    next
  }
  { print }
  END { if (! patched) exit 1 }
' "$env_source" > "$env_source.tmp" && mv "$env_source.tmp" "$env_source"

# The preflight requires explicit memory maxima, so zero is a real maximum,
# not Wasm3's historical "unspecified maximum" sentinel.
awk '
  $0 == "        io_runtime->memory.maxPages = maxPages ? maxPages : 65536;" {
    print "        io_runtime->memory.maxPages = maxPages;"
    patched = 1
    next
  }
  { print }
  END { if (! patched) exit 1 }
' "$env_source" > "$env_source.tmp" && mv "$env_source.tmp" "$env_source"
grep -q 'return wasm3_fuel_check ();' "$core_source" || {
  echo "could not install the pinned Wasm3 instruction-budget hook" >&2
  exit 1
}
grep -q 'm3_ExecuteNextOpWithFuel (d_m3OpAllArgs)' "$exec_defs" || {
  echo "could not instrument Wasm3 interpreter dispatch" >&2
  exit 1
}
grep -q 'if (function->module->startFunction >= 0)' "$env_source" || {
  echo "could not fix the pinned Wasm3 start-function index-zero check" >&2
  exit 1
}
grep -q 'io_runtime->memory.maxPages = maxPages;' "$env_source" || {
  echo "could not preserve a zero-page explicit Wasm memory maximum" >&2
  exit 1
}

wabt_archive_name="wabt-${WABT_VERSION}-${wabt_platform}.tar.gz"
wabt_archive="$download_dir/$wabt_archive_name"
wabt_url="https://github.com/WebAssembly/wabt/releases/download/${WABT_VERSION}/${wabt_archive_name}"
curl --fail --location --retry 5 --retry-all-errors --output "$wabt_archive" "$wabt_url"
printf '%s  %s\n' "$wabt_sha256" "$wabt_archive" | sha256sum --check --strict
tar -xzf "$wabt_archive" -C "$wabt_dir"
wat2wasm="$wabt_dir/wabt-${WABT_VERSION}/bin/wat2wasm"
test -x "$wat2wasm" || { echo "pinned WABT wat2wasm executable is missing" >&2; exit 1; }

module="$output_dir/wasm3-extension-probe.wasm"
alternate_module="$output_dir/wasm3-extension-probe-alt.wasm"
bad_abi_module="$output_dir/wasm3-extension-probe-bad-abi.wasm"
abi_trap_module="$output_dir/wasm3-extension-probe-abi-trap.wasm"
oversized_memory_module="$output_dir/wasm3-extension-probe-oversized-memory.wasm"
unbounded_memory_module="$output_dir/wasm3-extension-probe-unbounded-memory.wasm"
import_module="$output_dir/wasm3-extension-probe-import.wasm"
malformed_memory_module="$output_dir/wasm3-extension-probe-malformed-memory.wasm"
malformed_leb_module="$output_dir/wasm3-extension-probe-malformed-leb.wasm"
truncated_section_module="$output_dir/wasm3-extension-probe-truncated-section.wasm"
duplicate_section_module="$output_dir/wasm3-extension-probe-duplicate-section.wasm"
out_of_order_module="$output_dir/wasm3-extension-probe-out-of-order.wasm"
shared_memory_module="$output_dir/wasm3-extension-probe-shared-memory.wasm"
memory64_module="$output_dir/wasm3-extension-probe-memory64.wasm"
multiple_memory_module="$output_dir/wasm3-extension-probe-multiple-memory.wasm"
initial_over_max_module="$output_dir/wasm3-extension-probe-initial-over-max.wasm"
malformed_import_module="$output_dir/wasm3-extension-probe-malformed-import.wasm"
overflow_section_leb_module="$output_dir/wasm3-extension-probe-overflow-section-leb.wasm"
overflow_memory_leb_module="$output_dir/wasm3-extension-probe-overflow-memory-leb.wasm"
scalar_trap_module="$output_dir/wasm3-extension-probe-scalar-trap.wasm"
array_trap_module="$output_dir/wasm3-extension-probe-array-trap.wasm"
fuel_exhaustion_module="$output_dir/wasm3-extension-probe-fuel-exhaustion.wasm"
nonfinite_module="$output_dir/wasm3-extension-probe-nonfinite.wasm"
start_fuel_module="$output_dir/wasm3-extension-probe-start-fuel.wasm"
start_trap_module="$output_dir/wasm3-extension-probe-start-trap.wasm"
zero_max_memory_module="$output_dir/wasm3-extension-probe-zero-max-memory.wasm"
max_memory_boundary_module="$output_dir/wasm3-extension-probe-max-memory-boundary.wasm"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe.wat" -o "$module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_alt.wat" -o "$alternate_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_bad_abi.wat" -o "$bad_abi_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_abi_trap.wat" -o "$abi_trap_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_oversized_memory.wat" -o "$oversized_memory_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_unbounded_memory.wat" -o "$unbounded_memory_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_import.wat" -o "$import_module"
printf '\x00asm\x01\x00\x00\x00\x05\x03\x01\x01\x01' \
  > "$malformed_memory_module"
printf '\x00asm\x01\x00\x00\x00\x05\x81\x00\x00' > "$malformed_leb_module"
printf '\x00asm\x01\x00\x00\x00\x05\x03\x01\x01' > "$truncated_section_module"
printf '\x00asm\x01\x00\x00\x00\x05\x01\x00\x05\x01\x00' > "$duplicate_section_module"
printf '\x00asm\x01\x00\x00\x00\x02\x01\x00\x01\x01\x00' > "$out_of_order_module"
printf '\x00asm\x01\x00\x00\x00\x05\x04\x01\x03\x01\x01' > "$shared_memory_module"
printf '\x00asm\x01\x00\x00\x00\x05\x04\x01\x05\x01\x01' > "$memory64_module"
printf '\x00asm\x01\x00\x00\x00\x05\x07\x02\x01\x01\x01\x01\x01\x01' > "$multiple_memory_module"
printf '\x00asm\x01\x00\x00\x00\x05\x04\x01\x01\x02\x01' > "$initial_over_max_module"
printf '\x00asm\x01\x00\x00\x00\x02\x02\x00\x00' > "$malformed_import_module"
printf '\x00asm\x01\x00\x00\x00\x05\x80\x80\x80\x80\x10' > "$overflow_section_leb_module"
printf '\x00asm\x01\x00\x00\x00\x05\x08\x01\x01\x80\x80\x80\x80\x10\x01' > "$overflow_memory_leb_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_scalar_trap.wat" -o "$scalar_trap_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_array_trap.wat" -o "$array_trap_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_fuel_exhaustion.wat" -o "$fuel_exhaustion_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_nonfinite.wat" -o "$nonfinite_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_start_fuel.wat" -o "$start_fuel_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_start_trap.wat" -o "$start_trap_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_zero_max_memory.wat" -o "$zero_max_memory_module"
"$wat2wasm" "$repo_root/test/wasm3_extension_probe_max_memory_boundary.wat" -o "$max_memory_boundary_module"

probe="$output_dir/wasm3-probe"
worker="$output_dir/wasm3-worker"
if [[ "$wabt_platform" == windows-x64 ]]; then
  probe+=".exe"
  worker+=".exe"
fi
policy_fuzz="$output_dir/wasm3-policy-fuzz"
if [[ "$wabt_platform" == windows-x64 ]]; then
  policy_fuzz+=".exe"
fi
worker_protocol_test="$output_dir/wasm3-worker-protocol-test"
if [[ "$wabt_platform" == windows-x64 ]]; then
  worker_protocol_test+=".exe"
fi
"$compiler" -std=c99 -O2 -Wall -Wextra -Werror \
  -I"$script_dir" -o "$worker_protocol_test" \
  "$script_dir/worker_protocol.c" "$script_dir/worker_protocol_test.c"
worker_protocol_output="$("$worker_protocol_test")"
printf '%s\n' "$worker_protocol_output"
[[ "$worker_protocol_output" == "WASM3_WORKER_PROTOCOL=pass" ]]

if [[ "$wabt_platform" == windows-x64 ]]; then
  "$compiler" -std=c99 -O2 -Wno-int-to-pointer-cast -Wno-sign-compare \
    -DWASM3_WORKER_EXECUTABLE \
    -I"$wasm3_source_dir/source" -I"$script_dir" \
    -o "$worker" \
    "$script_dir/wasm3_extension_runtime.c" \
    "$script_dir/wasm3_worker.c" \
    "$script_dir/worker_protocol.c" \
    "$wasm3_source_dir"/source/*.c \
    -lm -Wl,--stack,8388608 -static-libgcc
else
  "$compiler" -std=c99 -O2 -Wno-int-to-pointer-cast -Wno-sign-compare \
    -DWASM3_WORKER_EXECUTABLE \
    -I"$wasm3_source_dir/source" -I"$script_dir" \
    -o "$worker" \
    "$script_dir/wasm3_extension_runtime.c" \
    "$script_dir/wasm3_worker.c" \
    "$script_dir/worker_protocol.c" \
    "$wasm3_source_dir"/source/*.c \
    -lm
fi
if [[ "$wabt_platform" == windows-x64 ]]; then
  export WASM3_WORKER_PATH="$(cygpath -w "$worker")"
else
  export WASM3_WORKER_PATH="$worker"
fi
worker_process_memory_limit=128MiB
if [[ "$host_os" == Darwin ]]; then
  worker_process_memory_limit=unavailable-darwin
fi

worker_stub="$output_dir/wasm3-worker-stub"
worker_host_test="$output_dir/wasm3-worker-host-test"
worker_stub_suffix=""
if [[ "$wabt_platform" == windows-x64 ]]; then
  worker_stub+=".exe"
  worker_host_test+=".exe"
  worker_stub_suffix=".exe"
fi
if [[ "$wabt_platform" == windows-x64 ]]; then
  "$compiler" -std=c99 -O2 -Wall -Wextra \
    -I"$wasm3_source_dir/source" -I"$script_dir" -o "$worker_stub" \
    "$script_dir/wasm3_worker_stub.c" "$script_dir/worker_protocol.c" \
    -static-libgcc
else
  "$compiler" -std=c99 -O2 -Wall -Wextra \
    -I"$wasm3_source_dir/source" -I"$script_dir" -o "$worker_stub" \
    "$script_dir/wasm3_worker_stub.c" "$script_dir/worker_protocol.c"
fi
for stub_mode in normal stall crash malformed truncated init-fail startup-stall call-error; do
  cp "$worker_stub" "$output_dir/wasm3-worker-stub-${stub_mode}${worker_stub_suffix}"
done
"$compiler" -std=c99 -O2 -Wno-int-to-pointer-cast -Wno-sign-compare \
  -I"$wasm3_source_dir/source" -I"$script_dir" \
  -o "$worker_host_test" \
  "$script_dir/wasm3_extension_runtime.c" \
  "$script_dir/wasm3_worker_host.c" \
  "$script_dir/worker_protocol.c" \
  "$script_dir/wasm3_worker_host_test.c" \
  "$wasm3_source_dir"/source/*.c -lm
worker_test_output="$("$worker_host_test" "$module" "$output_dir")"
printf '%s\n' "$worker_test_output"
[[ "$worker_test_output" == "WASM3_WORKER_FAILURE_TESTS=pass" ]]

"$compiler" -std=c99 -O2 -Wno-int-to-pointer-cast -Wno-sign-compare \
  -I"$wasm3_source_dir/source" -I"$script_dir" \
  -o "$probe" \
  "$script_dir/wasm3_extension_runtime.c" \
  "$script_dir/wasm3_worker_host.c" \
  "$script_dir/worker_protocol.c" \
  "$script_dir/wasm3_probe.c" \
  "$wasm3_source_dir"/source/*.c \
  -lm
"$compiler" -std=c99 -O2 -Wno-int-to-pointer-cast -Wno-sign-compare \
  -I"$wasm3_source_dir/source" -I"$script_dir" \
  -o "$policy_fuzz" \
  "$script_dir/wasm3_extension_runtime.c" \
  "$script_dir/wasm3_policy_fuzz.c" \
  "$wasm3_source_dir"/source/*.c \
  -lm
fuzz_output="$("$policy_fuzz")"
printf '%s\n' "$fuzz_output"
[[ "$fuzz_output" == "WASM3_POLICY_FUZZ_ITERATIONS=40960" ]]

# Run the same deterministic mutation corpus under ASan/UBSan when supported
# by the native compiler. Some native Windows toolchains do not ship runtimes.
if "$compiler" -std=c99 -O1 -g -fsanitize=address,undefined \
    -fno-omit-frame-pointer -Wno-int-to-pointer-cast -Wno-sign-compare \
    -I"$wasm3_source_dir/source" -I"$script_dir" \
    -o "$output_dir/wasm3-policy-fuzz-sanitized" \
    "$script_dir/wasm3_extension_runtime.c" \
    "$script_dir/wasm3_policy_fuzz.c" \
    "$wasm3_source_dir"/source/*.c -lm \
    > "$output_dir/sanitizer-build.log" 2>&1; then
  if [[ "$host_os" == Darwin ]]; then
    sanitizer_output="$(ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 \
      UBSAN_OPTIONS=halt_on_error=1 "$output_dir/wasm3-policy-fuzz-sanitized")"
  else
    sanitizer_output="$(ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 \
      UBSAN_OPTIONS=halt_on_error=1 "$output_dir/wasm3-policy-fuzz-sanitized")"
  fi
  printf '%s (ASan/UBSan)\n' "$sanitizer_output"
  [[ "$sanitizer_output" == "WASM3_POLICY_FUZZ_ITERATIONS=40960" ]]
  if [[ "$host_os" == Linux || "$host_os" == Darwin ]]; then
    "$compiler" -std=c99 -O1 -g -fsanitize=address,undefined \
      -fno-omit-frame-pointer -Wno-int-to-pointer-cast -Wno-sign-compare \
      -I"$wasm3_source_dir/source" -I"$script_dir" \
      -o "$output_dir/wasm3-probe-sanitized" \
      "$script_dir/wasm3_extension_runtime.c" \
      "$script_dir/wasm3_worker_host.c" \
      "$script_dir/worker_protocol.c" \
      "$script_dir/wasm3_probe.c" \
      "$wasm3_source_dir"/source/*.c -lm
    if [[ "$host_os" == Darwin ]]; then
      ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 \
        UBSAN_OPTIONS=halt_on_error=1 \
        "$output_dir/wasm3-probe-sanitized" "$module" 1 expect-lifecycle-stress
    else
      ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 \
        UBSAN_OPTIONS=halt_on_error=1 \
        "$output_dir/wasm3-probe-sanitized" "$module" 1 expect-lifecycle-stress
    fi
  fi
else
  echo "WASM3_POLICY_FUZZ_SANITIZERS=unavailable"
fi
libfuzzer_status="unavailable"
if "$compiler" --version 2>/dev/null | grep -qi clang; then
  fuzz_corpus="$output_dir/fuzz-corpus"
  mkdir -p "$fuzz_corpus"
  cp "$module" "$alternate_module" "$malformed_memory_module" \
    "$malformed_leb_module" "$truncated_section_module" \
    "$duplicate_section_module" "$out_of_order_module" \
    "$shared_memory_module" "$memory64_module" "$multiple_memory_module" \
    "$initial_over_max_module" "$malformed_import_module" \
    "$overflow_section_leb_module" "$overflow_memory_leb_module" \
    "$fuzz_corpus/"
  if "$compiler" -std=c99 -O1 -g -DWASM3_LIBFUZZER \
      -fsanitize=fuzzer,address,undefined -fno-omit-frame-pointer \
      -Wno-int-to-pointer-cast -Wno-sign-compare \
      -I"$wasm3_source_dir/source" -I"$script_dir" \
      -o "$output_dir/wasm3-policy-libfuzzer" \
      "$script_dir/wasm3_extension_runtime.c" \
      "$script_dir/wasm3_policy_fuzz.c" \
      "$wasm3_source_dir"/source/*.c -lm \
      > "$output_dir/libfuzzer-build.log" 2>&1; then
    "$output_dir/wasm3-policy-libfuzzer" -runs=20000 -max_len=256 \
      "$fuzz_corpus" > "$output_dir/libfuzzer-run.log" 2>&1
    tail -n 3 "$output_dir/libfuzzer-run.log"
    libfuzzer_status="passed"
  fi
fi

probe_output="$("$probe" "$module" 1)"
printf '%s\n' "$probe_output"
[[ "$probe_output" == "WASM3_EXTENSION_PROBE=pass" ]]
alternate_output="$("$probe" "$alternate_module" 2)"
printf '%s\n' "$alternate_output"
[[ "$alternate_output" == "WASM3_EXTENSION_PROBE=pass" ]]
independent_output="$("$probe" "$module" "$alternate_module" expect-independent-instances)"
printf '%s\n' "$independent_output"
[[ "$independent_output" == "WASM3_INDEPENDENT_INSTANCES=pass" ]]
lifecycle_output="$("$probe" "$module" 1 expect-lifecycle-stress)"
printf '%s\n' "$lifecycle_output"
[[ "$lifecycle_output" == "WASM3_LIFECYCLE_STRESS=pass cycles=128" ]]

invalid_module="$output_dir/invalid-module.wasm"
printf 'not a WebAssembly module\n' > "$invalid_module"
if "$probe" "$invalid_module" 1 > "$output_dir/invalid-module.log" 2>&1; then
  echo "Wasm3 accepted an invalid module" >&2
  exit 1
fi
oversized_module="$output_dir/oversized-module.wasm"
truncate -s $((16 * 1024 * 1024 + 1)) "$oversized_module"
if "$probe" "$oversized_module" 1 > "$output_dir/oversized-module.log" 2>&1; then
  echo "Wasm3 host accepted a module larger than the configured limit" >&2
  exit 1
fi
for rejection in \
  "$bad_abi_module:expect-abi-rejection" \
  "$abi_trap_module:expect-trap-rejection" \
  "$start_trap_module:expect-trap-rejection" \
  "$oversized_memory_module:expect-resource-rejection" \
  "$unbounded_memory_module:expect-resource-rejection" \
  "$import_module:expect-import-rejection" \
  "$malformed_memory_module:expect-malformed-rejection"; do
  rejection_module="${rejection%%:*}"
  rejection_expectation="${rejection#*:}"
  rejection_output="$("$probe" "$rejection_module" 1 "$rejection_expectation")"
  printf '%s (%s)\n' "$rejection_output" "$(basename "$rejection_module")"
  [[ "$rejection_output" == "WASM3_POLICY_REJECTION=pass" ]]
done
for malformed_case in \
  "$malformed_leb_module:expect-malformed-rejection" \
  "$truncated_section_module:expect-malformed-rejection" \
  "$duplicate_section_module:expect-malformed-rejection" \
  "$out_of_order_module:expect-malformed-rejection" \
  "$multiple_memory_module:expect-malformed-rejection" \
  "$malformed_import_module:expect-malformed-rejection" \
  "$overflow_section_leb_module:expect-malformed-rejection" \
  "$overflow_memory_leb_module:expect-malformed-rejection"; do
  malformed_module="${malformed_case%%:*}"
  malformed_expectation="${malformed_case#*:}"
  malformed_output="$("$probe" "$malformed_module" 1 "$malformed_expectation")"
  printf '%s (%s)\n' "$malformed_output" "$(basename "$malformed_module")"
  [[ "$malformed_output" == "WASM3_POLICY_REJECTION=pass" ]]
done
for resource_case in \
  "$shared_memory_module:expect-resource-rejection" \
  "$memory64_module:expect-resource-rejection" \
  "$initial_over_max_module:expect-resource-rejection"; do
  resource_module="${resource_case%%:*}"
  resource_expectation="${resource_case#*:}"
  resource_output="$("$probe" "$resource_module" 1 "$resource_expectation")"
  printf '%s (%s)\n' "$resource_output" "$(basename "$resource_module")"
  [[ "$resource_output" == "WASM3_POLICY_REJECTION=pass" ]]
done

for trap_case in \
  "$scalar_trap_module:expect-scalar-trap" \
  "$array_trap_module:expect-array-trap"; do
  trap_module="${trap_case%%:*}"
  trap_expectation="${trap_case#*:}"
  trap_output="$("$probe" "$trap_module" 1 "$trap_expectation")"
  printf '%s (%s)\n' "$trap_output" "$(basename "$trap_module")"
  [[ "$trap_output" == "WASM3_CALL_TRAP=pass" ]]
done
fuel_output="$("$probe" "$fuel_exhaustion_module" 1 expect-fuel-exhaustion)"
printf '%s (%s)\n' "$fuel_output" "$(basename "$fuel_exhaustion_module")"
[[ "$fuel_output" == "WASM3_FUEL_EXHAUSTION=pass" ]]
nonfinite_output="$("$probe" "$nonfinite_module" 1 expect-nonfinite-results)"
printf '%s (%s)\n' "$nonfinite_output" "$(basename "$nonfinite_module")"
[[ "$nonfinite_output" == "WASM3_NONFINITE_RESULTS=pass" ]]
start_fuel_output="$("$probe" "$start_fuel_module" 1 expect-fuel-rejection)"
printf '%s (%s)\n' "$start_fuel_output" "$(basename "$start_fuel_module")"
[[ "$start_fuel_output" == "WASM3_POLICY_REJECTION=pass" ]]
zero_max_memory_output="$("$probe" "$zero_max_memory_module" 1 expect-zero-max-memory)"
printf '%s (%s)\n' "$zero_max_memory_output" "$(basename "$zero_max_memory_module")"
[[ "$zero_max_memory_output" == "WASM3_ZERO_MAX_MEMORY=pass" ]]
max_memory_boundary_output="$("$probe" "$max_memory_boundary_module" 1 expect-max-memory-boundary)"
printf '%s (%s)\n' "$max_memory_boundary_output" "$(basename "$max_memory_boundary_module")"
[[ "$max_memory_boundary_output" == "WASM3_MAX_MEMORY_BOUNDARY=pass" ]]

(cd "$output_dir" && sha256sum "$(basename "$probe")" "$(basename "$worker")" wasm3-extension-probe.wasm \
  wasm3-extension-probe-alt.wasm wasm3-extension-probe-bad-abi.wasm \
  wasm3-extension-probe-abi-trap.wasm \
  wasm3-extension-probe-oversized-memory.wasm \
  wasm3-extension-probe-unbounded-memory.wasm wasm3-extension-probe-import.wasm \
  wasm3-extension-probe-malformed-memory.wasm \
  wasm3-extension-probe-malformed-leb.wasm wasm3-extension-probe-duplicate-section.wasm \
  wasm3-extension-probe-truncated-section.wasm \
  wasm3-extension-probe-out-of-order.wasm wasm3-extension-probe-shared-memory.wasm \
  wasm3-extension-probe-memory64.wasm wasm3-extension-probe-multiple-memory.wasm \
  wasm3-extension-probe-initial-over-max.wasm \
  wasm3-extension-probe-malformed-import.wasm \
  wasm3-extension-probe-overflow-section-leb.wasm \
  wasm3-extension-probe-overflow-memory-leb.wasm \
  wasm3-extension-probe-scalar-trap.wasm wasm3-extension-probe-array-trap.wasm \
  wasm3-extension-probe-fuel-exhaustion.wasm \
  wasm3-extension-probe-nonfinite.wasm \
  wasm3-extension-probe-start-fuel.wasm \
  wasm3-extension-probe-start-trap.wasm \
  wasm3-extension-probe-zero-max-memory.wasm \
  wasm3-extension-probe-max-memory-boundary.wasm \
  > wasm3-probe.sha256)
{
  printf 'wasm3_version=%s\n' "$WASM3_VERSION"
  printf 'wasm3_commit=%s\n' "$WASM3_COMMIT"
  printf 'wasm3_source_sha256=%s\n' "$WASM3_SHA256"
  printf 'wasm3_instruction_budget=1000000\n'
  printf 'wasm3_worker_protocol=1\n'
  printf 'wasm3_worker_backend=%s\n' \
    "$([[ "$wabt_platform" == windows-x64 ]] && echo windows-createprocess-job-object || echo posix-spawn-socketpair)"
  printf 'wasm3_worker_start_deadline_ms=5000\n'
  printf 'wasm3_worker_call_deadline_ms=1000\n'
  printf 'wasm3_worker_process_memory_limit=%s\n' "$worker_process_memory_limit"
  if [[ "$worker_process_memory_limit" != unavailable-darwin ]]; then
    printf 'wasm3_worker_process_memory_limit_bytes=134217728\n'
  fi
  printf 'worker_protocol_test=%s\n' "$worker_protocol_output"
  printf 'worker_failure_tests=%s\n' "$worker_test_output"
  printf 'wasm3_start_function_index_zero_fix=true\n'
  printf 'wasm3_array_staging_bytes=64\n'
  printf 'wasm3_zero_page_memory_max_preserved=true\n'
  printf 'wasm3_max_memory_boundary_tested=true\n'
  printf 'wasm3_policy_fuzz_iterations=40960\n'
  printf 'wasm3_policy_fuzz_sanitizers=%s\n' \
    "$([[ -f "$output_dir/wasm3-policy-fuzz-sanitized" ]] && echo enabled || echo unavailable)"
  printf 'wasm3_policy_libfuzzer=%s\n' "$libfuzzer_status"
  printf 'wabt_version=%s\n' "$WABT_VERSION"
  printf 'wabt_platform=%s\n' "$wabt_platform"
  printf 'wabt_archive_sha256=%s\n' "$wabt_sha256"
  printf 'compiler=%s\n' "$("$compiler" --version | head -n 1)"
  printf 'probe_sha256=%s\n' "$(sha256sum "$probe" | awk '{print $1}')"
  printf 'worker_sha256=%s\n' "$(sha256sum "$worker" | awk '{print $1}')"
  printf 'module_sha256=%s\n' "$(sha256sum "$module" | awk '{print $1}')"
  printf 'alternate_module_sha256=%s\n' "$(sha256sum "$alternate_module" | awk '{print $1}')"
  printf 'bad_abi_module_sha256=%s\n' "$(sha256sum "$bad_abi_module" | awk '{print $1}')"
  printf 'abi_trap_module_sha256=%s\n' "$(sha256sum "$abi_trap_module" | awk '{print $1}')"
  printf 'oversized_memory_module_sha256=%s\n' "$(sha256sum "$oversized_memory_module" | awk '{print $1}')"
  printf 'unbounded_memory_module_sha256=%s\n' "$(sha256sum "$unbounded_memory_module" | awk '{print $1}')"
  printf 'import_module_sha256=%s\n' "$(sha256sum "$import_module" | awk '{print $1}')"
  printf 'malformed_memory_module_sha256=%s\n' "$(sha256sum "$malformed_memory_module" | awk '{print $1}')"
  printf 'malformed_leb_module_sha256=%s\n' "$(sha256sum "$malformed_leb_module" | awk '{print $1}')"
  printf 'truncated_section_module_sha256=%s\n' "$(sha256sum "$truncated_section_module" | awk '{print $1}')"
  printf 'duplicate_section_module_sha256=%s\n' "$(sha256sum "$duplicate_section_module" | awk '{print $1}')"
  printf 'out_of_order_module_sha256=%s\n' "$(sha256sum "$out_of_order_module" | awk '{print $1}')"
  printf 'shared_memory_module_sha256=%s\n' "$(sha256sum "$shared_memory_module" | awk '{print $1}')"
  printf 'memory64_module_sha256=%s\n' "$(sha256sum "$memory64_module" | awk '{print $1}')"
  printf 'multiple_memory_module_sha256=%s\n' "$(sha256sum "$multiple_memory_module" | awk '{print $1}')"
  printf 'initial_over_max_module_sha256=%s\n' "$(sha256sum "$initial_over_max_module" | awk '{print $1}')"
  printf 'malformed_import_module_sha256=%s\n' "$(sha256sum "$malformed_import_module" | awk '{print $1}')"
  printf 'overflow_section_leb_module_sha256=%s\n' "$(sha256sum "$overflow_section_leb_module" | awk '{print $1}')"
  printf 'overflow_memory_leb_module_sha256=%s\n' "$(sha256sum "$overflow_memory_leb_module" | awk '{print $1}')"
  printf 'scalar_trap_module_sha256=%s\n' "$(sha256sum "$scalar_trap_module" | awk '{print $1}')"
  printf 'array_trap_module_sha256=%s\n' "$(sha256sum "$array_trap_module" | awk '{print $1}')"
  printf 'fuel_exhaustion_module_sha256=%s\n' "$(sha256sum "$fuel_exhaustion_module" | awk '{print $1}')"
  printf 'nonfinite_module_sha256=%s\n' "$(sha256sum "$nonfinite_module" | awk '{print $1}')"
  printf 'start_fuel_module_sha256=%s\n' "$(sha256sum "$start_fuel_module" | awk '{print $1}')"
  printf 'start_trap_module_sha256=%s\n' "$(sha256sum "$start_trap_module" | awk '{print $1}')"
  printf 'zero_max_memory_module_sha256=%s\n' "$(sha256sum "$zero_max_memory_module" | awk '{print $1}')"
  printf 'max_memory_boundary_module_sha256=%s\n' "$(sha256sum "$max_memory_boundary_module" | awk '{print $1}')"
  printf 'primary_output=%s\n' "$probe_output"
  printf 'alternate_output=%s\n' "$alternate_output"
  printf 'independent_instances_output=%s\n' "$independent_output"
  printf 'lifecycle_stress_output=%s\n' "$lifecycle_output"
  printf 'invalid_module_rejected=true\n'
  printf 'oversized_module_rejected=true\n'
  printf 'unsupported_abi_rejected=true\n'
  printf 'oversized_memory_rejected=true\n'
  printf 'unbounded_memory_rejected=true\n'
  printf 'host_import_rejected=true\n'
  printf 'malformed_memory_rejected=true\n'
} > "$evidence_dir/wasm3-probe-build.txt"

printf '%s\n' 'WASM3_RUNTIME=dynamic-module-load-pass'
