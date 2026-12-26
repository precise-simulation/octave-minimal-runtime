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

### D. Pre-resolved Cosmo extension blobs (cosmoext-style, deferred)

`cosmoext` (used by `cosmo-python`) pre-applies internal relocations to an
extension object and resolves external symbols at runtime from a symbol table
(`.symtab.{arch}`) carried in the APE ZIP directory. This deserves evaluation
because a Cosmopolitan-built Octave extension would use the same libc++ and
Cosmopolitan runtime ABI as the APE, unlike a host-native DSO.

The qualified core artifacts do not yet provide the required inputs. The
x86-64 `octave-cli.com` has no ZIP symbol table, and the AArch64 `octave-cli.com`
ZIP contains only zoneinfo and `.cosmo` entries. The separate
`octave-cli-linked.elf` artifact does contain an ELF symbol table (129,611
symbols on x86-64, including Octave C++ API symbols such as
`octave_value_list` and `symbol_table`), but the `.com` runtime artifacts
themselves have no mangled C++ symbol table.

A real cosmoext-style path would therefore need all of the following: package a
per-architecture symbol table in or alongside each APE; build extension objects
with the exact Cosmopolitan toolchain and Octave headers; implement load-time
relocation, TLS, constructor, exception/unwind, and unload handling; and patch
Octave's disabled DLD path to call the custom loader. Fat x86-64/AArch64
payloads could preserve portability, but this is a separate in-process
compatibility project rather than a small follow-up. It is deferred while the
portable worker API is qualified.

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
- `test/cosmopolitan_extension_rpc.m`: the end-to-end smoke test. It checks
  scalar calls, a 2-by-3 matrix round-trip, a 2-by-2 matrix square, wrong-shape
  rejection, subnormal identity, malformed values, oversized frames, and
  worker shutdown.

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
Intel macOS using the same x86-64 worker and Octave core artifacts. The
error-recovery follow-up passed in run `50957573855`.

The worker now also implements `MATRIX_SQUARE_2X2` as a nontrivial numerical
operation. It validates the four-element column-major 2-by-2 matrix, computes
its square, rejects wrong shapes with `BAD_MATRIX_SHAPE`, and rejects
non-finite results with `RESULT_OUT_OF_RANGE`. The cross-host test runs this
operation through both the fresh-session and persistent-session paths. The
same x86-64 worker artifact is replayed on Linux, Windows, and Intel macOS;
workflow run `51897074516` records the qualification for this slice.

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
4. **Octave ABI inventory and artifact audit:** complete for the decision. The
   loader source and docs establish the `.oct`/MEX entry points and ABI
   version checks. The qualified x86-64 and AArch64 core APEs do not carry a
   usable `.symtab.{amd64,arm64}` ZIP entry; the linked ELF sidecars contain
   ELF symbol tables, but a custom loader would still need symbol-table
   packaging and Octave DLD integration.
5. **Architecture decision:** complete. Choose the out-of-process portable
   worker API for portable user extensions; keep static DLD registration for
   in-process extensions; keep `cosmo_dlopen()` limited to self-contained
   host-native integrations; defer the cosmoext-style pre-resolved loader
   until symbol-table packaging and loader work are separately funded.
   Arbitrary in-process `.oct`/MEX loading stays disabled.
6. **Prototype and qualification:** complete for the portable worker slice.
   The same x86-64 worker APE has passed scalar, small-array, strict-framing,
   early-exit, and persistent-session error-recovery checks on Linux, Windows,
   and Intel macOS. The nontrivial `MATRIX_SQUARE_2X2` slice is qualified in
   workflow run `51897074516`; unload/exit and repeated-session behavior remain
   covered by the same test.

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
Octave-specific ABI requirements. The host-loader experiment is conclusive:
self-contained host DSOs work, but DSOs importing APE symbols crash under both
eager and lazy resolution.

The same-worker cross-host RPC qualification has passed for scalar, array,
framing, lifecycle, and persistent-session behavior, and the worker now
implements a nontrivial 2-by-2 matrix-square operation. The artifact audit also
shows why a cosmoext-style in-process loader is deferred: current APEs lack the
embedded per-architecture symbol table that such a loader expects, and Octave's
static-DLD path has no custom relocation loader. The chosen architecture is the
portable out-of-process worker API with arbitrary in-process `.oct`/MEX loading
kept disabled; this branch remains unmerged pending review.
