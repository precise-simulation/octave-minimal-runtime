# Portable WebAssembly extension runtime

## Scope

This experiment is independent of Cosmopolitan and of Octave's native `.oct` /
MEX loader investigation. It evaluates WebAssembly as a separately specified,
portable extension format, hosted by a native process. It does not attempt to
load native shared libraries, link against Cosmopolitan, or claim `.oct`/MEX
binary compatibility.

## Initial implementation

- Runtime: Wasm3 v0.5.0, pinned to commit
  `6b8bcb1e07bf26ebef09a7211b0a37a446eafd52` and source archive SHA-256
  `b778dd72ee2251f4fe9e2666ee3fe1c26f06f517c3ffce572416db067546536c`.
- Module assembler: WABT 1.0.42, Linux x86-64 release archive SHA-256
  `84895407a6bbb80e918f33b16b2fb2206021c150b6bc9ff6f761263a745ab131`.
- Host probe: `util/wasm3/wasm3_extension_runtime.[ch]` and
  `util/wasm3/wasm3_probe.c`.
- Test modules: `test/wasm3_extension_probe.wat` and
  `test/wasm3_extension_probe_alt.wat`.
- Reproducible native-host build: `util/wasm3/build_probe.sh`.
- Independent CI: `.github/workflows/wasm3-extension-runtime.yml`.

The probe loads each module from a separate `.wasm` file at runtime and checks
scalar `f64` calls, preservation of the smallest positive subnormal, and
in-place array-memory calls. It also rejects an export with the wrong function
signature and rejects arrays above the current eight-element API limit. Module
files are capped at 16 MiB; malformed and oversized modules are rejected. The
host reacquires linear memory after a call before reading results so a guest
`memory.grow` cannot leave a stale host pointer. The alternate module explicitly
grows its memory during the array call, exercising that path. The two modules
intentionally implement different increments, proving that behavior comes from
the selected runtime-loaded module rather than a hard-coded host implementation.
Both modules place a sentinel data byte immediately after the 64-byte ABI v1
array-staging region; the eight-element probe verifies that host staging does
not overwrite guest data outside the reserved range. A separate probe keeps
both modules loaded at once, checks their distinct outputs, and grows only the
alternate instance's memory to verify independent runtime ownership.

## Isolated worker and current qualification

The isolated-worker protocol is now specified in
`util/wasm3/worker-protocol.md`. Protocol v1 defines a 24-byte big-endian
header, request identifiers, bounded operation payloads, binary64 bit-pattern
transport, response validation, lifecycle states, deadlines, and platform
containment requirements. A standalone header codec and deterministic malformed
header test are included in `util/wasm3/worker_protocol.[ch]` and
`util/wasm3/worker_protocol_test.c`; the native probe build runs this test.
The parent starts one persistent worker per module instance using the explicit
absolute executable path in `WASM3_WORKER_PATH`. It reads and validates module
bytes before process creation, transfers those bytes over the private channel,
and the worker repeats binary policy validation before loading. The public
`wasm3_module` layout and ABI v1 call signatures remain unchanged; its existing
environment pointer stores the private parent-side worker state while loaded.
Scalar and array calls preserve binary64 bit patterns and only copy successful,
validated results into caller buffers.

The POSIX backend uses `posix_spawn`, a private `socketpair`, monotonic `poll`,
and `waitpid`. It retries interrupted and partial I/O, places the worker in a
dedicated process group, and kills/reaps it on timeout, protocol failure, or
unexpected exit. The worker applies a 128 MiB address-space limit on Linux,
plus an 8 MiB stack and 10-second CPU limits. Darwin does not provide a usable
`setrlimit` hard process-memory cap (`RLIMIT_DATA` is rejected and `RLIMIT_AS`
aliases `RLIMIT_RSS`), so macOS workers retain the stack and CPU limits while
guest linear memory remains capped at 16 MiB. The Windows backend uses native
`CreateProcess`, a private local named pipe with overlapped I/O, and a Job
Object configured for kill-on-close, one active process, 128 MiB process
memory, and 10 seconds of process CPU time. Windows worker processes are native
PE executables even when built through the existing MSYS2 UCRT64 CI shell.

Startup has a 5-second monotonic deadline, including IPC connection and module
initialization; each execution request has a 1-second parent-enforced deadline.
Timeout, malformed response, broken IPC, and abnormal process exit permanently
invalidate the handle. Free requests shutdown, waits briefly for a clean exit,
then terminates and reaps any remaining process. The fake-worker suite verifies
successful scalar/array exchange, startup and execution stalls, initialization
failure, worker crash, mismatched response identifier, truncated response,
missing executable, UTF-8 diagnostic forwarding, and unusable-handle behavior
after failure.

The native host matrix targets Linux x86-64, Apple Silicon macOS, and Windows
x86-64. Each host uses its native C compiler and a separately checksum-pinned
WABT release archive; no Cosmopolitan compiler, APE, or runtime is involved.
The initial versioned extension ABI is now specified and enforced at module
load. The binary preflight now rejects all imports, unbounded/shared/memory64
memories, multiple memories, non-canonical LEB encodings, duplicate or
out-of-order standard sections, truncated sections, and linear-memory maxima
above 16 MiB before Wasm3 instantiates the module. Calls have a
1,000,000-operation interpreter budget enforced by a reproducible patch to
Wasm3's dispatch path. The build also corrects Wasm3 0.5.0's start-function
index-zero check, and tests an index-zero start trap and fuel-exhausting start.
The pinned runtime's zero-page memory-maximum sentinel collision is corrected
as well; regressions verify both a zero-maximum memory and growth to, but not
beyond, the 256-page maximum.
Trap, fuel exhaustion, and non-finite-result tests verify that failed calls do not modify
caller-owned output buffers. The native probe also verifies typed missing-export
and invalid-argument statuses without modifying caller-owned outputs. A worker
native crash or stack exhaustion now terminates the worker process and is
reported to the parent as a failed handle; the parent process remains available
to free that handle. The process boundary and resource limits are containment
measures, not a complete OS sandbox.

The preflight policy parser has a dedicated Wasm3-only mutation harness in
`util/wasm3/wasm3_policy_fuzz.[ch]`. Its fixed-seed run exercises 40,960
mutated inputs derived from valid and malformed module headers, import
sections, memory limits, and section encodings. The native build runs this
corpus under AddressSanitizer and UndefinedBehaviorSanitizer when supported by
the selected compiler. Clang builds additionally enable a 20,000-run
coverage-guided libFuzzer session seeded from the malformed-module fixtures.
The parser's internal test entry point rejects null buffers and inputs above
the 16 MiB module limit before walking section bytes. Deterministic rejection
fixtures cover initial memory greater than its declared maximum, malformed
empty-import sections, and overflowing section-size and memory-limit LEBs.
The runtime probe also repeats worker module load, scalar/array execution, and
cleanup for 128 cycles; Linux and macOS builds run this lifecycle stress case
under ASan/UBSan when the compiler supports the sanitizers (with leak detection
on Linux). The Linux build has passed the protocol, fake-worker failure, parser
mutation, sanitizer, ABI, trap, fuel, memory-boundary, and lifecycle suites.
The native Windows process backend has passed an MSVC compile check and the
fake-worker success, timeout, crash, malformed-response, truncated-response,
and failed-initialization tests. Full MinGW Windows and macOS qualification is
left to the platform CI matrix.

POSIX process groups let the parent terminate the worker and ordinary children,
but a compromised native worker could deliberately escape its process group.
Windows Job Object active-process limits prevent ordinary worker child-process
creation. Both platforms retain the launching user's privileges; inherited
filesystem, environment, and OS authority are not comprehensively sandboxed.
These tests exercise the host policy parser, not Wasm3's complete binary
validator, and do not constitute exhaustive fuzzing or a security audit.

The initial ABI v1 contract and compatibility rules are recorded in
`plans/in-progress/wasm3-extension-abi-v1.md`. The host now requires an
`abi_version () -> i32` export returning `1` before accepting a module.

Wasm3 is in minimal-maintenance mode. Keep its source pinned, review security
and resource limits before accepting untrusted modules, and do not expose host
filesystem or process capabilities implicitly.
