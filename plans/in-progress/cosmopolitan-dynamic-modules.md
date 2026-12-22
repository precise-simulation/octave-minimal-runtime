# Cosmopolitan dynamic `.oct` / MEX module investigation

## Objective

Determine whether the Cosmopolitan Octave APE can support user-supplied `.oct`
and MEX extensions without giving up the single-artifact, multi-OS runtime
contract. Do not weaken the existing static-DLD or no-host-loader checks until
a replacement design passes a real extension compatibility test.

## Current baseline

- The Cosmopolitan toolchain is pinned to 5.0.0.
- Octave 11.3.0 is configured with `SHARED_LIBS=no`; both `HAVE_DLOPEN_API` and
  `HAVE_LOADLIBRARY_API` must remain undefined.
- Selected DLD functions are linked into `liboctinterp` and registered in the
  generated built-in table. `gzip`, `convhulln`, and `__delaunayn__` are covered
  by runtime probes.
- Arbitrary `.oct` and MEX files are currently expected to fail with Octave's
  explicit “support for dynamically loaded libraries was unavailable or
  disabled” diagnostic.
- The existing native companion transport proves that an APE can communicate
  with a host-native child process, but it does not provide in-process module
  semantics.

## Loader findings

Cosmopolitan's `cosmo_dlopen()` is not a drop-in implementation of POSIX
`dlopen()`. Its documented purpose is loading host-native libraries such as
GUI and GPU libraries. The exact repository-pinned 5.0.0 source archive was
inspected locally: `libc/dlopen/dlopen.c` explicitly warns that foreign
libraries cannot link symbols defined by the executable, making this API
unsuitable for high-level-language plugin systems. Its public
`libc/dlopen/dlfcn.h` exposes separate `cosmo_dlopen`, `cosmo_dlsym`,
`cosmo_dltramp`, `cosmo_dlclose`, and `cosmo_dlerror` entry points; ordinary
POSIX `dlopen` is not the advertised Cosmopolitan API.

Cosmopolitan 5.1.0 was released on 2026-12-14 after this repository pinned
5.0.0. Its release notes describe a substantially improved `cosmo_dlopen`
integration with host libc, including host TLS and thread-creation facilities.
The exact 5.1.0 `libc/dlopen/dlopen.c` source was also inspected: it retains
the same warning that foreign libraries cannot link symbols defined by the
executable. The improvement makes host-native libraries more interoperable
with host libc; it does not make Octave's executable symbols available to
ordinary extension DSOs. 5.1.0 remains an optional comparison target, not a
silent replacement for the qualified 5.0.0 toolchain.

The relevant upstream references are the
[APE specification](https://github.com/jart/cosmopolitan/blob/master/ape/specification.md),
[dynamic-loader implementation](https://github.com/jart/cosmopolitan/blob/master/libc/dlopen/dlopen.c),
and [Cosmopolitan issue #278](https://github.com/jart/cosmopolitan/issues/278),
which discusses self-contained DSOs and why libraries importing executable
symbols are problematic. Exact 5.0.0 and 5.1.0 source inspections confirm the
documented executable-symbol restriction applies to both releases.

Consequences:

1. Simply enabling Octave's normal DLD configure probes and routing `dlopen`
   to `cosmo_dlopen()` is not a valid solution. Ordinary `.oct`/MEX modules
   import Octave/liboctave/liboctinterp symbols and expect the host process's
   C/C++ ABI, runtime, exception handling, and often global state.
2. A host-native module can only be loaded on its matching OS/architecture and
   only if its dependency and symbol contract is made explicit. That would be
   a platform-specific extension facility, not portable `.oct`/MEX loading.
3. A portable extension artifact would need to be another APE (or another
   architecture/OS-neutral representation) and execute out of process. The
   existing companion IPC is a useful starting point, but a generic Octave
   extension RPC would have to model the Octave/MEX API and data ownership;
   transparent compatibility is not established.

## Candidate designs to evaluate

### A. Host-native DSO bridge (limited, not portable)

Use `cosmo_dlopen()` for a host-specific `.dll`, `.dylib`, or `.so`, with a
small stable C ABI that does not import symbols from the APE. This may be
useful for explicitly supported host integrations, but it does not satisfy
ordinary `.oct`/MEX compatibility and must not be described as portable module
loading. First verify the pinned 5.0.0 API and platform coverage rather than
assuming current upstream behavior.

### B. Out-of-process portable extension worker

Package or distribute the extension as a separate APE and communicate over a
versioned RPC protocol. Start with a narrow, opaque-handle C ABI and a small
demonstrator; do not attempt to proxy the full MEX API initially. Evaluate
process lifecycle, crash isolation, callbacks, arrays/copies, errors, signals,
and transport behavior on Linux, Windows, and macOS. This is the strongest
candidate for a genuinely portable extension artifact, but it may be a new
extension API rather than binary-compatible `.oct`/MEX support.

### C. Build-time/static module registration

Retain the current model and provide a reproducible way to add selected DLD
objects to the APE at build time. This preserves direct in-process Octave API
semantics and portability, but requires rebuilding the runtime for each
extension set and is not runtime loading.

### D. Portable WebAssembly modules inside the worker

Embed a WebAssembly interpreter in the portable worker APE and load a separate
`.wasm` module at worker startup. The module is architecture/OS-neutral and can
be replaced without rebuilding the worker. This would provide genuinely
runtime-loaded portable extensions, but through a new WASM ABI rather than
binary-compatible `.oct`/MEX entry points.

Wasm3 is a plausible interpreter for a first spike: its v0.5.0 C API exposes
`m3_ParseModule`, `m3_LoadModule`, `m3_FindFunction`, `m3_Call`, and
`m3_GetResults`; the project documents Cosmopolitan support since v0.4.9 and
ships a `wasm3-cosmopolitan.com` build in v0.4.8. The v0.5.0 tag is pinned to
`6b8bcb1e07bf26ebef09a7211b0a37a446eafd52`; its source archive SHA-256 is
`b778dd72ee2251f4fe9e2666ee3fe1c26f06f517c3ffce572416db067546536c`. The
project is MIT-licensed, but its maintainers currently describe it as being in
minimal-maintenance mode, so security review and version pinning are required.

The next experiment is to link Wasm3 statically into a Cosmopolitan worker,
load a tiny `.wasm` module at runtime, and invoke scalar and array exports over
the existing RPC session. Qualify the exact same worker APE and `.wasm` module
on Linux, Windows, and macOS. This is a separate extension format, not a claim
of MEX or `.oct` binary compatibility.

The first native-host C-API spike is implemented in
`wasm3_extension_runtime.[ch]` and `wasm3_probe.c`. A WSL/GCC build against the
pinned Wasm3 sources loaded both sample modules at runtime and passed scalar
`f64`, subnormal identity, and in-place array-memory calls. The next gate is
the same probe built with Cosmopolitan 5.0.0 and replayed on the three x86-64
hosts. The Cosmopolitan APE build and its two runtime module-load tests pass in
the Linux builder. Initial consumer-host jobs exposed an artifact-mode issue:
GitHub artifact extraction did not preserve the APE executable bit. Windows
passed; Linux and macOS failed before process startup with `Permission denied`.
The consumer workflow now restores the executable bit before invoking the
probe; rerun qualification is pending.

## Portable worker prototype

The repository already qualifies persistent child-process communication with
`popen2`, bounded line reads, callbacks, `waitpid`, EOF detection, and cleanup.
That makes a separate APE worker the smallest credible portable extension
prototype without changing Octave's C++ core or pretending that host DSOs are
portable.

The first slice now consists of:

- `util/cosmopolitan/extension-worker.c`: a pure-C APE worker implementing a
  version-1 line protocol (`READY 1`, `REQ`, `RES`/`ERR`, `EXIT`, `BYE`).
- `test/cosmopolitan_extension_call.m`: a process-per-call convenience wrapper
  over the persistent session API.
- `test/cosmopolitan_extension_session.m`: a persistent `open`/`call`/`close`
  API that starts the worker with `popen2`, validates finite real scalar/array
  inputs, checks responses, and reuses one worker across multiple request IDs.
- `test/cosmopolitan_extension_rpc.m`: the end-to-end smoke test. It checks a
  scalar call, a 2-by-3 matrix round-trip, subnormal identity, malformed
  values, oversized frames, and worker shutdown.

The current protocol is deliberately narrow. It transfers single/double scalar
values and real arrays of up to eight elements as binary64
text frames, not pointers or Octave/MEX object layouts. The wrapper rejects
integer classes to avoid silent rounding above 2^53, caps request/response
frames at 254 bytes, checks for early child exit, and reaps the worker on both
success and failure. The worker returns structured errors for malformed
values and unknown operations and preserves finite subnormal inputs. Complex
values, callbacks, cancellation, and binary framing are deferred. The
persistent-session API was added after the first three-host qualification and
passed a local host-Octave `--no-init-path` integration test, including multiple
request IDs over one stable worker PID. Its dedicated Cosmopolitan cross-host
qualification passed in workflow run `50957242704` on Linux, Windows, and
Intel macOS using the same x86-64 worker and Octave core artifacts.
Workflow run `50957573855` also passed structured worker-error recovery on all
three hosts: an unknown operation returned an `ERR` frame, and a subsequent
valid request succeeded in the same worker session and PID.

Framing accepts LF and CRLF, strips only the single CR immediately preceding
LF, and rejects embedded CR or NUL bytes. Array response fields are
space-delimited, tokenized, and validated completely rather than relying on a
numeric scanner that could silently ignore trailing junk.
Worker `ERR` frames are surfaced as a structured `worker_error`; a persistent
session remains usable after an operation-level error, and the test sends a
successful request afterward to prove recovery.

Octave 11.3's two-argument `popen2` defaults to asynchronous mode: POSIX pipe
reads are nonblocking and Windows uses `PIPE_NOWAIT`. The wrapper's
`fread`/`fclear` retry loop with `tic`/`toc` therefore provides a real bounded
read rather than blocking indefinitely; `waitpid(..., WNOHANG())` detects a
child that exits before producing its next frame.
The dedicated workflow builds the worker once with Cosmopolitan 5.0.0 and
replays that same worker APE with the already-qualified x86-64 Octave core APE
on Linux, Windows, and Intel macOS. Workflow run `50954539884` passed the
scalar worker baseline on all three hosts with the same worker and core
artifacts. Small-array support and strict CR/NUL framing were added afterward;
their first qualification builds caught and fixed M-file syntax and
`--no-init-path` assumptions. Workflow run `50956428931` now passes the full
small-array and strict-framing integration on Linux, Windows, and Intel macOS
with the same x86-64 worker and Octave core artifacts. The wrapper also
validates the operation as a single uppercase ASCII token (maximum 31
characters), preventing line-protocol injection while still allowing the
worker to report unknown operations.
The follow-up workflow run `50956595731` also passed the early-child-exit
reaping check on Linux, Windows, and Intel macOS.

This is a new portable extension API, **not** transparent `.oct` or MEX binary
compatibility. The architecture recommendation is therefore:

- keep arbitrary in-process `.oct`/MEX loading disabled for the portable APE;
- use static DLD registration when an extension must run in-process and use
  Octave's native C++/MEX API;
- use a separate APE worker and versioned IPC for extensions that can accept a
  process boundary and a restricted data-transfer contract;
- reserve `cosmo_dlopen()` for explicitly host-native integrations that do not
  import symbols from Octave or the APE executable.

## Octave 11.3 extension ABI findings

The upstream Octave 11.3.0 loader source and API documentation establish two
different extension contracts:

- **`.oct`:** the loader searches for the exported `G<function>` entry point
  (with an underscore-mangled fallback), casts it to
  `octave_dld_fcn_getter`, and invokes a C-linkage getter with a C++ signature
  returning `octave_function *`. The module then uses Octave C++ types such as
  `octave_value_list`, the `OCTAVE_API_VERSION` guard, and interpreter symbols.
- **MEX:** the loader searches for `mexFunction`, inspects the optional
  `__mx_has_interleaved_complex__` marker, and requires a matching
  `__octave_mex_soversion__`. MEX modules use `liboctmex` and Octave's MEX
  runtime implementation; the MEX API's C function entry point does not make
  the binary ABI portable across operating systems.

The documented Octave 11.3 API version is `api-v61`; its library ABI includes
`liboctinterp-15` and `liboctave-13`. These are compatibility checks within a
matching native Octave build, not a stable cross-platform plugin ABI. Native
Linux, macOS, and Windows runtime builds also use different compiler/runtime
linkage, further ruling out one host DSO as a portable extension payload.

Sources: [Octave 11 dynamic loader](https://docs.octave.org/doxygen/11/d5/d52/dynamic-ld_8cc_source.html),
[Octave 11.3 MEX documentation](https://docs.octave.org/v11.3.0/Mex_002dFiles.html),
[Octave 11.3 `.oct` documentation](https://docs.octave.org/v11.3.0/Getting-Started-with-Oct_002dFiles.html),
and [Octave API version header](https://docs.octave.org/doxygen/11/df/dfc/version_8h.html).

## Investigation sequence and acceptance gates

1. **Pinned API audit:** complete. The exact 5.0.0 and 5.1.0 loader source
   retains the warning that host DSOs cannot import executable symbols.
2. **Symbol-resolution experiment:** added as
   `util/cosmopolitan/build_dlopen_probe.sh` and gated by
   `.github/workflows/cosmopolitan-dlopen-investigation.yml`. It builds a
   self-contained host DSO and a DSO importing a symbol defined by the APE,
   then checks both eager and lazy loading. The first hosted run passed the
   self-contained DSO load/call (`value=23`). The importing DSO exited with
   status 139 during `RTLD_NOW` loading, before `cosmo_dlopen` returned; this
   was not a clean unresolved-symbol diagnostic. The probe now distinguishes
   this crash from a normal loader error and also tests whether `RTLD_LAZY`
   defers the crash until the imported symbol is called. The second hosted run
   confirmed the eager-load crash; the expanded hosted run then confirmed
   `RTLD_LAZY` loads and resolves the extension entry point but SIGSEGVs when
   that entry point calls the unresolved APE symbol.
3. **Portable worker prototype:** implemented the scalar `ADD_ONE` worker and
   `IDENTITY` worker operations and M-file caller. The host-native protocol
   fixture passes valid, invalid-value, unknown-operation, and subnormal
   cases; it also rejects unterminated input frames. The cross-host workflow
   builds one worker APE and tests it with the qualified x86-64 Octave core on
   Linux, Windows, and Intel macOS. Workflow run `50954539884` passed on all
   three hosts with the same x86-64 Octave core and worker APE. Earlier runs
   caught and fixed `--no-init-path` path construction and Octave's logical
   `strncmp` semantics. The wrapper now also rejects line-injected and
   overlength operation tokens before launching a worker.
4. **Octave ABI inventory:** substantially complete from Octave 11.3.0 loader
   source and docs; a real native module's undefined-symbol inventory remains
   a useful confirmatory step.
5. **Architecture decision:** choose among a deliberately limited host-native
   bridge, a new portable worker API, or static registration. Keep arbitrary
   `.oct`/MEX loading rejected until the chosen path passes its acceptance
   tests.
6. **Prototype and qualification:** build a real nontrivial extension and
   exercise load, call, result transfer, error handling, unload/exit, and
   repeated calls on every claimed OS/architecture. Test the exact same
   portable artifact on each host if portability is claimed.

## Non-goals and safety rails

- Do not claim that `cosmo_dlopen()` makes ordinary `.oct` or MEX modules
  portable.
- Do not enable the normal Octave dynamic-loader configure macros merely to
  make configure succeed.
- Do not introduce host-native DSOs into the APE's own dependency closure.
- Preserve all current static-DLD, runtime-contract, and host-dependency-trace
  checks while experimenting.
- Keep the work independent of application source and other repositories.

## Status

Investigation opened on branch `investigate/cosmopolitan-dynamic-modules` from
the current `main` baseline. The pinned 5.0.0 and follow-up 5.1.0
implementations explicitly rule out using `cosmo_dlopen()` for ordinary
high-level-language plugins. Octave 11.3.0 `.oct` and MEX modules have
Octave-specific ABI requirements. The host-loader experiment is now conclusive:
self-contained host DSOs work, but DSOs importing APE symbols crash under both
eager and lazy resolution. The remaining empirical gate is the same-worker
cross-host RPC test; once it passes, the portable worker API can be expanded
from scalar frames toward arrays and persistent sessions without claiming
binary-compatible `.oct`/MEX loading.
