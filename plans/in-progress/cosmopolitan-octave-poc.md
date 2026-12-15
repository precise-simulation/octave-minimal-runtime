# Cosmopolitan headless Octave proof of concept

## Objective

Determine whether GNU Octave 11.3 can be adapted into a useful headless
Cosmopolitan executable for the FEATool runtime contract.

The proof of concept is successful if one x86-64 Cosmopolitan-built Octave
executable can run on both Linux and Windows and execute a reduced FEATool
contract covering core interpreter behavior, sparse linear solves, MAT-v7
persistence, JSON/file I/O, and external processes without depending on a host
Octave installation.

This first portability target does not require a single physical file. The same
`octave.com` may initially use an adjacent, architecture-neutral Octave `.m` and
data tree so interpreter and operating-system behavior can be debugged
independently of APE ZIP packaging. A later packaging milestone will embed those
read-only resources in APE `/zip` when practical and qualify the resulting
one-file artifact separately.

This work is an experimental port. It does not replace the existing native
Windows, Linux, or macOS runtime builders until the acceptance criteria below
have been demonstrated and the remaining numerical/runtime gaps are understood.

## Why a source port is required

The existing headless Linux runtime is dynamically linked. It contains Octave
shared libraries, core `.oct` modules, a qualification MEX, and a substantial
native dependency closure. GNU Octave 11.3 also requires shared libraries and a
dynamic-linking API in its normal configure path.

Cosmopolitan APE programs are statically linked and do not provide a portable
DSO mechanism suitable for Octave `.oct` or MEX modules. The POC therefore needs
an explicit static-Octave mode rather than a compiler substitution alone.

The intended model is:

```text
Cosmopolitan APE executable
  + Octave interpreter and liboctave code linked statically
  + required numerical libraries linked statically
  + selected former .oct functions registered as built-ins
  + Octave .m/data files packaged beside the executable or in APE /zip
```

General runtime loading of third-party `.oct`, `.mex`, `.so`, `.dylib`, or
`.dll` modules is outside the initial POC.

## Initial scope

Target GNU Octave 11.3.0, matching the currently qualified runtime. Start with
x86-64 and use Cosmopolitan's architecture-specific compiler directly. Build and
test on Linux first, then execute the same artifact on Windows.

The initial POC includes:

- the headless Octave CLI and interpreter;
- core `.m` execution and filesystem primitives;
- runtime operating-system detection where Octave currently chooses Windows or
  POSIX behavior at compile time;
- BLAS/LAPACK sufficient for dense and sparse FEATool solves;
- the SuiteSparse subset needed by Octave's sparse solver path;
- MAT-v7 persistence, JSON encoding/decoding, temporary files, paths,
  environment variables, and diary behavior;
- `system`/process execution on Linux and Windows;
- a reduced FEATool contract that excludes external MEX loading until static
  extension registration has been implemented.

The initial POC excludes:

- Qt, FLTK, OpenGL, plotting, waitbars, and other GUI support;
- arbitrary `.oct` or MEX loading;
- the current embedded-Python bridge MEX and Tk/PyRuntime integration;
- HDF5, FFTW, Qhull, and libcurl until the core interpreter and sparse solver
  path work;
- Intel macOS qualification until the Linux+Windows x86-64 path is stable;
- AArch64 and a combined x86-64+AArch64 APE until x86-64 is proven;
- performance tuning beyond what is needed to establish functional viability.

## Repository layout for the experiment

Keep the existing platform builders intact. Add the Cosmopolitan experiment as
an independent build path so failures or experimental patches do not disturb
the qualified native releases.

Expected additions are:

```text
util/build_cosmopolitan_deps.sh
util/build_octave_runtime_cosmopolitan.sh
util/cosmopolitan/
  octave-11.3.0.patch          # or a small ordered patch series
  README.md                    # patch rationale and upstream references
test/featool_runtime_contract_cosmopolitan.m
.github/workflows/build-cosmopolitan-poc.yml
```

Use the same pinned Octave source archive and checksum as the native source
builders. Pin Cosmopolitan to an exact upstream revision for repeatability.

## Milestone 1: toolchain and hello-world APE

Add a reproducible Cosmopolitan bootstrap that records the exact toolchain
revision and compiler identity. Build a trivial x86-64 APE and run the same file
on the Linux build host and a Windows runner.

Acceptance criteria:

- the Cosmopolitan toolchain is downloaded or built from a pinned revision;
- checksums or an equivalent immutable source revision are recorded;
- one produced APE runs successfully on Linux x86-64 and Windows x86-64;
- the workflow preserves evidence needed to reproduce the build.

This milestone isolates toolchain/bootstrap failures before Octave is involved.

### Early dependency feasibility spike

After the toolchain bootstrap works, independently test the intended numerical
ABI before debugging it through Octave. These are small throwaway/linkage probes,
not a replacement for the later numerical milestone.

Build static Cosmopolitan test programs that exercise, in order:

1. BLAS through a candidate C-compatible implementation;
2. LAPACK through the same implementation without `libgfortran` or
   `libquadmath`;
3. the minimum SuiteSparse/UMFPACK path expected by Octave sparse solves.

Evaluate OpenBLAS first with a static, conservative configuration such as
`NOFORTRAN=1`, `NO_SHARED=1`, a fixed architecture target, and no dynamic CPU
dispatch. If that path cannot provide the LAPACK ABI Octave requires, record the
gap before considering f2c-translated reference BLAS/LAPACK or another smaller
implementation.

This spike is successful when tiny C/C++ programs can link only against
Cosmopolitan-built static numerical libraries and run on Linux and Windows.
Failure here should be diagnosed independently of the Octave build system.

## Milestone 2: static Octave core

Patch Octave 11.3.0 with a narrowly scoped Cosmopolitan/static mode.

The first source changes should:

1. permit `--disable-shared --enable-static` for the Cosmopolitan build;
2. bypass the configure-time requirement for `dlopen`/`LoadLibrary` in that
   mode;
3. compile the interpreter and liboctave code into static archives and link a
   single `octave-cli` executable;
4. make file-based dynamic module loading fail clearly instead of attempting to
   use unsupported host DSO behavior;
5. avoid unrelated upstream refactoring so the patch remains reviewable.

Do not port the full DLD module set at this stage. Configure Octave with optional
features disabled aggressively enough to produce the smallest interpreter that
can execute core `.m` code.

Acceptance criteria:

- Octave configures and links as a Cosmopolitan x86-64 executable;
- `octave-cli --quiet --eval "disp(1+1)"` succeeds on Linux;
- the same executable succeeds on Windows;
- startup does not depend on host Octave shared libraries.

If the interpreter cannot be linked after a bounded set of source/configure
patches, stop here and document the linker/source blockers before porting any
numerical dependencies.

## Milestone 3: runtime OS abstraction

Cosmopolitan selects the host operating system at runtime, while Octave has many
compile-time Windows/POSIX branches. Add the minimum runtime dispatch needed for
headless FEATool behavior.

Prioritize:

- `ispc`, `ismac`, and related platform reporting;
- path separators, drive letters, absolute-path handling, and temp paths;
- generated/configured constants that currently bake host behavior at build
  time, including file/path separators, shell paths, executable suffixes, null
  devices, and temporary-directory conventions;
- environment variables and current-directory operations;
- `system`, process creation, pipes, exit status, and quoting;
- shell selection and command quoting without assuming `/bin/sh` or `cmd` was
  fixed at configure time;
- memory-mapping and file-offset assumptions where Windows host behavior differs
  from Unix, including allocation-granularity constraints when relevant;
- filesystem rename/remove/stat behavior used by the contract.

Prefer a small Octave portability shim around Cosmopolitan APIs over scattered
host checks throughout unrelated code.

Acceptance criteria:

- the same APE reports Linux behavior when run on Linux and Windows behavior
  when run on Windows;
- file/path primitives pass on both hosts;
- the external-process contract succeeds with `/bin/sh` on Linux and `cmd` on
  Windows using the same executable.

## Milestone 4: minimum numerical stack

Port only the libraries needed to establish FEATool's core sparse solve path.
Build static libraries with the Cosmopolitan toolchain and keep architecture
specific build products separate.

Recommended order:

1. a BLAS implementation and LAPACK path without a GNU Fortran runtime;
2. the required SuiteSparse components;
3. Octave sparse matrix integration and linear solve support.

OpenBLAS should first be evaluated with its no-Fortran/f2c-compatible path. If
that is unsuitable, evaluate a smaller BLAS/LAPACK implementation before
attempting to port `libgfortran` or `libquadmath` to Cosmopolitan.

Acceptance criteria:

- dense matrix arithmetic works;
- the `test_sparse_fem_stationary`, `test_backward_euler_transient`, and
  `test_sparse_newton` portions of `test/featool_runtime_contract.m` pass on
  Linux and Windows;
- no host BLAS/LAPACK/SuiteSparse library is opened at runtime.

This is the first useful FEATool viability checkpoint.

## Milestone 5: persistence and runner primitives

Enable the non-HDF5 storage and runtime features needed by the core runner.

Acceptance criteria:

- MAT-v7 save/load roundtrip passes;
- JSON encode/decode and ordinary file publication pass;
- temporary directories, `pwd`, Octave path manipulation, environment changes,
  cleanup-on-error, and diary behavior pass;
- the reduced Cosmopolitan contract passes completely on Linux and Windows.

At this checkpoint the project should have a useful headless numerical APE even
though `eigs`, FFT, HDF5, geometry modules, URL I/O, and MEX remain incomplete.

## Milestone 6: ARPACK and generalized eigen solves

ARPACK-NG is a high-risk dependency because the current build uses GNU Fortran.
Treat it as an independent experiment rather than coupling it to the initial
interpreter port.

Evaluate, in order:

1. a reproducible f2c translation of the required ARPACK sources;
2. a maintained C/C++ implementation that can preserve Octave `eigs`
   semantics closely enough for FEATool;
3. only if necessary, a Cosmopolitan-compatible Fortran runtime strategy.

Acceptance criteria:

- the generalized eigen test in the FEATool contract passes on Linux and
  Windows;
- numerical residuals meet the existing contract tolerance;
- the implementation does not introduce a host Fortran runtime dependency.

If no maintainable ARPACK path is found, record this as a principal blocker to
full FEATool parity even if the rest of the POC succeeds.

Implementation checkpoint (2026-12-13): the first option above is viable at the
dependency level. ARPACK-NG 3.9.1 is translated with the already-qualified
32-bit f2c ABI, using the complete 84-source serial closure. A narrow staged
normalization removes 150 executable scalar array constructors, replaces 30
double-complex `AIMAG` uses with `DIMAG`, and rewrites three double-complex
`CMPLX(..., Kind=Kind(0d0))` expressions to `DCMPLX`; exact counts guard
against upstream drift. The generated C is compiled with `-fcommon`, archived,
and checked for all six ARPACK entry points referenced by Octave. The archive has
no GNU Fortran or quadmath runtime dependency.

The standalone qualified archive has SHA-256
`44920ff32d828ce4026eb51b75c3f0abfaf29f14aad826d342c427523102a0d5`
and size 831,920 bytes (0.793 MiB). Its Linux reverse-communication APE probe
prints `COSMOPOLITAN_ARPACK=pass`, and the corrected CI path also executes that
same APE successfully on Windows. Octave's ARPACK configure self-test requires
one additional upstream-source rewrite: its private hidden CHARACTER-length
declaration is changed from 64-bit C `long` to the same 32-bit `int` used by
the adapted f2c runtime.

Workflow run `49109447117` completes Milestone 6. The ARPACK-enabled
41,578,496-byte (39.652 MiB) APE has SHA-256
`3562e7130392079a373f3e56c2d2457c722200598078b0f95383476a294898ad`.
The exact same APE passed `FEATOOL_CONTRACT:generalized-eigen=pass` and the
complete `featool_runtime_contract('cosmopolitan-reduced')` on Linux, Windows,
and Intel macOS. The existing generalized-eigen test requires the eigenvalue to
remain between 9 and 11 and the infinity-norm residual to stay below `1e-8`,
so the numerical acceptance criterion is exercised directly rather than inferred
from an ARPACK smoke test. The artifact stages only Octave's pinned upstream
`eigs.m` wrapper; its remaining normal-path dependencies are compiled built-ins,
so no broader script-library install was needed. Milestone 6 is therefore
**complete** without a host Fortran runtime.

## Milestone 7: statically registered Octave DLD functions

Replace the subset of `.oct` modules needed by the target contract with static
built-ins.

The preferred source approach is:

1. compile selected `libinterp/dldfcn` sources into the interpreter rather than
   as libtool modules;
2. make `DEFUN_DLD`/`DEFMETHOD_DLD` participate in built-in registration for
   the Cosmopolitan static mode;
3. extend Octave's built-in generator so the selected DLD functions are
   installed into the symbol table during startup;
4. keep arbitrary file-based module loading disabled.

Make this milestone demand-driven. Only convert a DLD function when an already
enabled FEATool contract path requires functionality that currently lives in
`libinterp/dldfcn`. Do not port DLD registration machinery merely to reproduce
the current `.oct` inventory. FFTW- and Qhull-backed functions should normally
wait for the optional-dependency milestone unless a concrete FEATool requirement
moves them earlier.

Acceptance criteria:

- selected former `.oct` functions are callable without external module files;
- Octave produces a clear unsupported error for attempts to load arbitrary
  external `.oct` or MEX files;
- no dynamic loader path is required for the registered functions.

Workflow run `49118748645` completes Milestone 7 at commit `67a7466`. The
reduced FEATool contract does not currently call any `libinterp/dldfcn`
function, so this milestone qualifies the selective registration mechanism with
`gzip` rather than pulling a deferred optional dependency forward. zlib was
already part of the qualified core closure. The build links the existing
`gzip.cc` object into `liboctinterp`, extends `mk-builtins.pl` with explicit
`--dld-function=NAME` selection, and registers only `gzip` during symbol-table
startup. `bzip2`, which shares the same source file, is explicitly checked to
remain absent from the built-in registry.

The identical 41,598,976-byte (39.672 MiB) APE has SHA-256
`def239125bba8b69d4f9ec90ca9d4cb7f7eaca5ff963d31c461fbff43c3ef8b6`,
an increase of 20,480 bytes (0.020 MiB) over the Milestone 6 checkpoint. Its
checksummed static-DLD probe has SHA-256
`65ed4b31599101c10a21e21eb547b2c8b81e41ab24c8767601345c625c1d642c`.
`gzip` reports as a built-in and performs real compression without an external
`.oct` file. The same probe also creates arbitrary `.oct` and MEX files and
requires both calls to fail with Octave's explicit
`support for dynamically loaded libraries was unavailable or disabled when
liboctave was built` diagnostic. The static-DLD probe and the complete reduced
FEATool runtime contract passed on Linux, Windows, and Intel macOS. Milestone 7
is therefore **complete** without enabling a dynamic-loader API or broadening
the optional dependency set.

## Milestone 8: optional dependency parity

Add the remaining headless dependencies one at a time, with a functional test
after each addition:

- FFTW for `fft`;
- HDF5 C library for `save -hdf5`/`load` if required by FEATool workflows;
- Qhull for `convhull`, `delaunay`, and related geometry functions;
- zlib and minimal curl/TLS for `file://` and HTTPS URL I/O;
- readline/ncurses only if interactive CLI behavior is worth the additional
  porting surface.

Prefer static, reduced-feature configurations. Do not reproduce the current
Linux dependency closure wholesale when a smaller implementation satisfies the
FEATool runtime contract.

Acceptance criteria:

- the existing Linux numerical qualification expression has an equivalent
  Cosmopolitan form and passes;
- the full non-MEX FEATool runtime contract passes on Linux and Windows;
- runtime tracing shows no unexpected native dependency outside the APE and
  intended host configuration/data files.

The Milestone 8 implementation keeps that closure demand-driven. FFTW 3.3.10
is built twice as static double- and single-precision libraries with threading,
MPI, OpenMP, and Fortran disabled. HDF5 1.14.6 is reduced to the static C core,
uses the already-qualified zlib, and disables its dynamic plugin path under
Cosmopolitan so the dependency cannot reintroduce `dlopen`/`dlsym` references.
Qhull 8.0.2 builds only the reentrant `qhullstatic_r` archive; only `convhulln`
and `__delaunayn__` are selected for static DLD registration because those are
the compiled entry points required by the current `convhull` and `delaunay`
paths. The upstream `convhull.m`, `delaunay.m`, and `delaunayn.m` wrappers are
staged beside the APE rather than installing Octave's full script tree.

URL parity uses a static curl 8.23.0 build with the small protocol surface that
Octave's core URL-transfer implementation actually references. HTTPS adds a
static OpenSSL 3.0.22 build with modules, DSO loading, engines, assembly, and
autoloaded configuration disabled; Cosmopolitan uses its direct `getrandom`
API for OpenSSL entropy. The qualification artifact carries a local test CA and
HTTPS server fixture, and `CURLOPT_CAINFO` provides explicit trust on every host
instead of depending on a native certificate store. Readline/ncurses remain
disabled because the headless FEATool path does not require interactive CLI
editing.

The integrated `cosmopolitan_numerical_runtime.m` gate is the Cosmopolitan
counterpart of the Linux numerical expression: sparse solve, public `eigs`,
`fft`, public `convhull`/`delaunay`, HDF5 save/load, `urlread(file://...)`, and
JSON. Individual FFTW, HDF5, Qhull, file-URL, and HTTPS probes remain in the
workflow as dependency-local diagnostics. Arbitrary `.oct` and MEX loading
stay disabled and continue to be checked separately by the static-DLD probe.

Milestone 8 is qualified by the core build from workflow run `49188262038` at
commit `5ff4492` plus the final cross-host qualification run `49191687879`.
The core run completed the static optional-dependency builds and the Linux
FFTW, HDF5, Qhull, file-URL, HTTPS, numerical-parity, native-dependency-trace,
reduced FEATool contract, and static-DLD gates. The host-only run then
checksummed and executed that exact artifact on Linux, Windows, and the x86-64
`macos-15-intel` runner; every host reported the optional-dependency probes,
`COSMOPOLITAN_NUMERICAL_RUNTIME=pass`,
`OCTAVE_HTTPS_TRACE_NATIVE_DEPS=pass`,
`OCTAVE_RUNTIME_TRACE_NATIVE_DEPS=pass`,
`FEATOOL_RUNTIME_CONTRACT=pass`, and `OCTAVE_STATIC_DLD:gzip=pass`.

The qualified APE is 53,198,848 bytes (50.734 MiB), SHA-256
`4095c0bd89ebe4196f40e333b11eb8b6eedd5b37163e9c83fe1d19ec8bfbec74`.
That is 11,599,872 bytes (11.0625 MiB) larger than the Milestone 7 APE. The
checksummed static-DLD probe has SHA-256
`54a7b77a8a13068b43a11572d867b02ce2fab38acbbe0ab3bb461bab1ffb0293`;
the integrated numerical-parity script has SHA-256
`6a6a3fae4d058585ff606236ded85235e0211d970a9ac9db9c9370f35a742329`.
Readline/ncurses stay out of the closure, and the runtime trace audits found no
host copy of the bundled numerical, compression, TLS, URL, or terminal-library
families. Milestone 8 is therefore **complete**.

## Milestone 9: FEATool bridge strategy

Do not recreate general portable MEX loading. The Milestone 8 APE deliberately
rejects arbitrary `.oct` and MEX files, and that boundary remains part of the
runtime contract.

The FEATool integration was traced through the current FEATool, direct bridge,
and PyRuntime implementations after Milestone 8 qualification. The relevant
contract is much smaller than the general MEX API:

- all production calls to the native `bridge(...)` entry point are contained in
  `featool/python/pyengine.m`; the other FEATool callers consume `pyengine`
  lifecycle, call, progress, and runtime-query semantics rather than the MEX
  filename or loader directly;
- the current PyRuntime backend exposes only `init`, `uidlg`, `uidlg_fes`, and
  `progress` on this path;
- Python-to-FEATool callbacks are synchronous and enter one allowlisted host
  target, `pyruntime_host_callback`, with either zero outputs or a two-output
  request/reply result;
- FEATool already treats bridge ownership and a failed first initialization as
  process-lifetime state, so a replacement boundary does not need unload or
  restart semantics inside one Octave process.

The existing direct MEX cannot be linked into the APE unchanged. Its host side
discovers and resolves the MEX/Matrix API from dynamically loaded providers and
uses MEX lock/exit hooks. Its Python side discovers a staged shared CPython,
loads it dynamically, resolves the `Py*` API at runtime, and depends on native
extension loading. PyRuntime GUI startup then imports `_tkinter` and Tcl/Tk;
the progress implementation additionally resolves Tk entry points from the
active native Tk provider. Preserving that design in-process would therefore
turn this milestone into a Cosmopolitan port of CPython, its extension loader,
Tcl/Tk, `_tkinter`, and the host GUI backends rather than a FEATool bridge port.

### Decision

Keep the numerical Octave runtime inside the static APE and keep CPython/Tk in
a host-native companion process. This is a FEATool-specific process boundary,
not a revival of general MEX loading or the retired generic TCP/RTBridge path.
The existing native MEX path remains the normal FEATool path on conventional
MATLAB/Octave runtimes.

The portable path should preserve these ownership rules:

1. `pyengine` remains the FEATool-side owner and public compatibility seam. A
   Cosmopolitan transport adapter is selected only for the portable runtime;
   ordinary hosts continue to use `bridge.mex*`.
2. One host-native companion is started lazily for one Octave process and owns
   CPython, PyRuntime, and Tk for that process lifetime. `pyengine('stop')`
   disables FEATool use without trying to unload/reinitialize Python, matching
   the current lifecycle contract.
3. Host-to-companion operations are limited to the current backend surface:
   `init`, `uidlg`, `uidlg_fes`, and `progress`. The wire value contract is the
   existing core bridge value subset used by those calls; this boundary does
   not create an arbitrary Python execution or general RPC API.
4. Companion-to-host calls are limited to synchronous
   `pyruntime_host_callback` notifications/request-replies while one `pyengine`
   call owns the callback context. Nested bridge calls remain rejected.
5. The transport is local, inherited from the child process, and private to the
   parent/child pair. Prefer framed stdin/stdout pipes if the APE can qualify a
   persistent bidirectional child; do not use a listening TCP service merely to
   reproduce the former runtime bridge.
6. The portable APE continues to reject arbitrary `.oct`/MEX loading and must
   not acquire a dependency on the companion's Python/Tk/native libraries.
   Native-closure auditing for the companion is separate from the APE's static
   dependency audit.

### First executable slice

Before changing FEATool or PyRuntime, qualify the transport primitive with the
same x86-64 APE on Linux, Windows, and Intel macOS. The probe must start one
child, exchange more than one framed request/reply over the same process, carry
an unsolicited child-to-parent callback request between those replies, return
the parent's response to the child, and detect child exit/protocol corruption
without hanging. `system()` qualification from earlier milestones proves
process creation but not this persistent two-way contract. Use Octave's
existing bidirectional-process support if it works on all three hosts; otherwise
add only the smallest dedicated static child-pipe primitive required by this
FEATool transport.

After that probe passes, implement the companion/adapter against the existing
FEATool contract. Do not broaden the protocol to cover arbitrary MEX functions,
general Python calls, background callbacks, or asynchronous dialogs.

Acceptance criteria for the implemented bridge path are:

- `pyengine('start')`, `check`, `stop`/re-enable, terminal failed-init behavior,
  and runtime reporting preserve the current observable lifecycle;
- one ordinary modal `pydlg` round trip succeeds through the companion and
  returns the same normalized value shape as the direct bridge;
- one zero-output callback and one two-output callback execute synchronously in
  Octave while the dialog call owns the callback context;
- progress begin/update/poll/end works without dispatching unrelated Tk events;
- the FES `uidlg_fes` path can perform its existing synchronous host-eval/action
  callback round trips;
- companion loss or malformed framing fails the active call deterministically
  and leaves the Python owner terminal/restart-required rather than silently
  starting a second interpreter;
- the existing static-DLD probe still rejects arbitrary `.oct` and MEX files,
  and the numerical/TLS native-dependency trace gates remain unchanged for the
  APE;
- the exact portable APE and the matching host-native companion package are
  identified independently in qualification evidence.

This completes the Milestone 9 strategy decision. The remaining work is an
implementation track beginning with the cross-host persistent-child transport
probe; general MEX compatibility is not required for POC success.

### Companion implementation handoff

The traced FEATool/PyRuntime contract is narrow enough to freeze the portable
wire protocol before implementation. Use a four-byte unsigned big-endian frame
length followed by UTF-8 JSON. Every frame carries protocol version `1`, a
frame kind, and an integer request identifier. The only frame kinds are:

- `req`: Octave-to-companion request with one allowlisted operation and an
  argument array;
- `res`: companion-to-Octave completion for the matching request;
- `cb`: synchronous companion-to-Octave callback request tied to the active
  outer request, with callback output arity `0` or `2`;
- `cbres`: Octave's completion of that callback.

Freeze the top-level JSON shapes rather than letting the two implementations
grow independently:

- request: `{"v":1,"kind":"req","id":N,"op":OP,"args":[...]}`;
- successful response:
  `{"v":1,"kind":"res","id":N,"ok":true,"value":VALUE}`;
- backend failure:
  `{"v":1,"kind":"res","id":N,"ok":false,"error":{"name":NAME,"message":MESSAGE}}`;
- callback:
  `{"v":1,"kind":"cb","id":N,"nout":0|2,"event":EVENT}`;
- successful callback response:
  `{"v":1,"kind":"cbres","id":N,"ok":true,"values":[...]}`;
- callback failure:
  `{"v":1,"kind":"cbres","id":N,"ok":false,"error":{"name":NAME,"message":MESSAGE}}`.

`N` is a positive monotonically increasing request id in the exact integer
range `1..2147483647`. Only one outer request may be outstanding; a callback
reuses that outer request id, and only one callback may be outstanding while
the parent is waiting for its `cbres`. A zero-output successful callback uses
an empty `values` array; a two-output callback uses exactly two values.
Reject missing, unexpected, or wrong-typed fields rather than silently
accepting protocol extensions.

The request operation allowlist is exactly `init`, `uidlg`, `uidlg_fes`, and
`progress`. Callback frames have no target selector: the only target is
`pyruntime_host_callback`. There is no module name, Python callable name,
source string, registry lookup, eval/exec operation, background callback, or
network-visible endpoint in the protocol.

The maximum JSON payload is 67,108,864 bytes (64 MiB); length zero, a larger
length, a partial header/payload that does not complete within 30 seconds after
its first byte arrives, invalid UTF-8/JSON, a wrong version/kind/id, unexpected
frame ordering, write failure, or EOF is a transport/protocol failure. A valid
`res` with `ok=false` is instead an ordinary backend failure: propagate it
without poisoning an already-READY owner. An `init` backend failure remains
terminal because the existing `pyengine` initialization contract is terminal.
Transport/protocol failure or interruption makes the companion owner
FAILED/restart-required, closes the channels, terminates/reaps the child if
necessary, and never starts a replacement in the same Octave process.

Plain JSON values preserve scalar logicals, finite real numeric scalars,
character rows, and scalar structs. Use tagged envelopes only when ordinary
JSON would lose the MATLAB/Octave value contract:

- `{"featool_bridge_type__":"none"}` for the bridge's reserved empty/None
  value;
- `{"featool_bridge_type__":"cell","shape":[...],"data":[...]}` for cell
  arrays;
- `{"featool_bridge_type__":"num","shape":[...],"data":[...]}` for every
  real numeric value that is not a finite scalar, including empty/non-scalar
  arrays and scalar NaN/Inf, with `"nan"`, `"+inf"`, and `"-inf"` tokens for
  non-finite elements;
- `{"featool_bridge_type__":"log","shape":[...],"data":[...]}` for
  non-scalar logical arrays;
- `{"featool_bridge_type__":"struct","shape":[...],"fields":[...],
  "data":[...]}` for struct arrays.

Shaped payload data is flattened in Octave column-major order and decoded with
the explicit shape. This preserves distinctions used by the current FEATool
dialogs, including numeric empty versus `cell(1,0)`, row/column orientation,
popup/list/table cells, struct-array shape, and NaN/Inf. Complex, sparse,
function-handle, class-object, and arbitrary Python-object transport remain out
of scope because no traced bridge call requires them. Scalar MATLAB string
objects normalize to character rows at this boundary, matching the current
direct bridge contract.

Keep Python-side conversion aligned with the existing direct bridge rather than
inventing GUI-specific values. Tagged cells/structs retain their explicit shape
and map through the qualified `bridge_types.CellArray`/`StructArray`
semantics; shaped numeric/logical data is reconstructed from column-major wire
data with the same dialog normalization rules used today (empty numeric/logical
arrays normalize to `None`, two-dimensional vectors flatten, and non-vector
shapes reconstruct nested indexing). On the result path,
`pyruntime.backend.run` already applies `normalize_output`; the companion
encoder must recognize the exact one-field
`{"featool_pydlg_none": true}` sentinel as the wire `none` value, map
`CellArray`/`StructArray` with their recorded shape, map ordinary
list/tuple results to a cell row, and encode supported NumPy arrays by shape and
column-major data when the qualified package contains NumPy. Reject the reserved
`featool_bridge_type__` key in an ordinary struct on either direction.

The Milestone 8 qualified APE exposes `jsonencode`, `jsondecode`, `fread`,
`fwrite`, `typecast`, `bitshift`, `bitand`, and the required scalar/container
constructors as built-ins under `--no-init-path`. `swapbytes` is not available
in that mode, so encode/decode the four length-header octets explicitly instead
of adding an m-file dependency for byte swapping. Octave's `jsondecode`
sanitizes invalid object keys (for example, `$` becomes `x_`), so
`featool_bridge_type__` is the reserved tag key and must not be emitted as an
ordinary scalar-struct field on this boundary. `unicode2native` and
`native2unicode` are also unavailable there, but no replacement is needed:
the qualified APE's `jsonencode` emits UTF-8 bytes directly and a raw `uint8`
JSON payload converted back with built-in `char` round-trips non-ASCII text
through `jsondecode`.

The companion should be an additive layer on each existing qualified FEATool
platform runtime root rather than a replacement Python/Tk distribution. Reuse
the exact qualified CPython/Tk tree and exact qualified cp314 PyRuntime package
bytes. Add one small root-level bootstrap such as
`featool_pyruntime_companion.py` and launch it with the runtime's own Python:

- Windows x86-64: `<root>/python.exe`;
- Linux x86-64: `<root>/bin/python3.14`;
- Intel macOS: `<root>/python-home/bin/python3.14`.

Transport selection itself must not be inferred from `uname()`, a `.com`
filename, missing MEX helpers, compiler strings, or an arbitrary local Python.
As part of the post-transport-gate adapter work, add one exact APE built-in
marker, `__featool_cosmopolitan_runtime__()`, whose value is the character row
`featool-cosmopolitan-1`. `pyengine` checks for that exact built-in/value
before any call to `mexext`, `ispc`, `which`, or `mislocked`: an absent
marker selects the existing direct-MEX path, the expected marker selects the
companion path, and a present-but-unknown marker is an unsupported portable
runtime error rather than a fallback to MEX.

After that transport decision, the portable adapter selects its packaged root
from the runtime host rather than from the Octave build target. The current
direct-MEX path uses `mexext()`; that function, along with `ispc`, `ismac`,
`isunix`, and `computer`, is not available in the qualified APE under
`--no-init-path`. `uname()` is a built-in and reports the actual host
(`Windows` and `x86_64` on the qualified APE when run on Windows), so the
portable selector uses `uname().sysname` and `uname().machine`. Keep the
existing `mexext()` selector unchanged for normal MATLAB/Octave direct-MEX
deployments.

Launch with `-I -S -B` and preserve the Octave process working directory. The
current embedded bridge does not change Python cwd, so changing it to the
runtime root would alter relative-path behavior. The bootstrap resolves
`<root>` from its own `__file__`, sets `TCL_LIBRARY=<root>/tcl/tcl8.6` and
`TK_LIBRARY=<root>/tcl/tk8.6` inside the child before importing GUI code,
inserts only that runtime root into `sys.path`, installs a synthetic
`hostbridge` module whose `call` supports only
`pyruntime_host_callback` with output arity `0` or `2`, and then imports
`pyruntime.backend.run`. Reserve stdin/stdout exclusively for framed protocol
traffic; redirect Python-level stdout to stderr before importing application
code, and inherit stderr for diagnostics so an unread third pipe cannot block
the child.

The synthetic `hostbridge.call` surface can be stricter than the native MEX
module because the traced PyRuntime caller has one exact form:
`hostbridge.call("pyruntime_host_callback", event, nout=0|2)`. Require exactly
one event argument and one of those two arities. A successful zero-output
callback returns Python `None`; a successful two-output callback returns the
two decoded values as a tuple. A failed `cbres` raises in the companion call so
the existing PyRuntime callback error path remains synchronous and attributable.

Keep existing direct-MEX package metadata immutable. The additive composition
layer owns a fixed root-level `featool-pyruntime-companion.json` manifest with
`format_version: 1`. Its schema records `protocol_version: 1`, platform
(`win-x64`, `linux-x64`, or `macos-x64`), relative Python executable,
exact argv `["-I","-S","-B"]`, inherited-cwd semantics, relative
bootstrap filename and SHA-256, Tcl/Tk roots, backend
`pyruntime.backend:run`, fixed callback target and allowed output arities,
the exact `PYRUNTIME-BUILD.json` identity/hash, and
`max_frame_bytes: 67108864`. The existing qualified PyRuntime artifact
supplies platform-specific compiled filenames and hashes; composition reads
those from its build metadata rather than guessing or renaming them. The
root-level bootstrap stays in this composition layer; `pyruntime/companion.py`
is part of the compiled PyRuntime package and therefore must also be included in
the package import/qualification probes.

On the FEATool side, make the owner record explicit about its transport kind.
The existing direct-MEX owner gains `transport='mex'` and otherwise keeps its
current `mex_path`, `runtime_path`, `backend_path`, `dispatcher_path`,
`gui`, and `failure` identity. A portable owner uses
`transport='companion'` and pins the selected runtime root, companion
manifest/bootstrap identity, Python executable, child PID, child stdin/stdout
handles, dispatcher path, GUI configuration, failure text, and next request id.
Route CALL, PROGRESS, and both initialization call sites through one internal
dispatch helper; its MEX branch remains the existing `bridge(...)` call while
the companion branch writes one framed request and pumps `res`/`cb` frames.
`l_verify_owner` branches on transport before touching MEX-only helpers: the
companion path must never call `which('bridge')`, `mislocked`, `mexext`, or
loaded-MEX inspection. It does keep the existing dispatcher shadow check and
READY/enabled/active lifecycle rules.

The real companion frame pump must also preserve the Windows stream behavior
qualified by this milestone. A zero-byte `fread` with `feof` set is not
sufficient evidence that the peer died. While waiting for the first byte of the
next frame, clear the stream after an empty read, poll the child with
`waitpid(pid, WNOHANG)`, and remain interruptible. A modal `uidlg` or
`uidlg_fes` may legitimately wait for human input with no frame traffic, so
there is no overall idle-response deadline for those calls; the 30-second limit
starts only after a frame has begun. A reaped child, channel write failure,
partial/corrupt frame, or interrupted dispatch makes that owner
terminal/restart-required. `pyengine('check')` remains a local
ownership/liveness check rather than adding a health or ping operation to
PyRuntime.

Portable path identity should also use APE built-ins instead of inheriting the
direct path's Java/Octave-library fallbacks. Under `--no-init-path`, the
qualified APE provides `canonicalize_file_name`, `make_absolute_filename`,
`is_absolute_filename`, `mfilename`, `functions`, `strcmp`, and `strcmpi` as
built-ins, while `fileattrib`, `fullfile`, `fileparts`, `which`, and `dir` are
not available. On Windows the APE presents canonical paths in Cosmopolitan
POSIX form (for example `/agent-dev/...`) and `canonicalize_file_name` preserves
input case, so compare canonicalized paths with `strcmpi` when
`uname().sysname == "Windows"` and `strcmp` otherwise. Dispatcher verification
can use `functions(@pyruntime_host_callback).file` plus the callback's own
`mfilename('fullpath')`, avoiding `which` on the portable path.

`pyengine('runtime')` needs the same transport split. Direct-MEX discovery
continues to select by `mexext()` and require the matching `bridge.mex*` plus
the existing runtime manifest. Portable discovery selects the platform
directory with `uname()`, reads the additive companion manifest, and validates
the declared Python executable/bootstrap/PyRuntime composition without trying
to resolve or load `bridge`. It should return the same public
`available/path/implementation/version` fields so existing callers do not need
to know which transport will be used. Source-tree development overrides remain
on the direct path unless they are explicitly given a companion manifest; do
not infer a portable child from an arbitrary local Python installation.

### Persistent-child transport progress

As of 2026-12-14, the first executable Milestone 9 slice has cleared the
required three-host gate. The qualified candidate at commit `5b26fd425` keeps
Octave's public `popen2` surface and limits the Cosmopolitan portability patch
to process creation and stream behavior:

- Cosmopolitan `popen2` uses two inherited `socketpair` streams and
  `posix_spawnp` so one child remains available for repeated request/reply and
  callback traffic without adding a listening service;
- on Windows, `program_invocation_name()` is reported in Cosmopolitan form
  such as `/C/.../octave-cli.com`, while `posix_spawnp` requires a native
  drive spelling. The spawn path now converts only that leading drive form to
  `C:/...` and leaves the child's argv unchanged;
- Cosmopolitan Windows can report a zero-byte socket read with `feof == 1`
  and an unrelated stale `errno` while the peer is still alive. The probe now
  reads frames bytewise, treats an empty read during a live bounded request as
  transient, and verifies EOF only after the child has been reaped;
- the build probe records the child-transport command's exit status explicitly
  before checking its success sentinel, so future CI failures retain the
  transport diagnostic instead of disappearing through shell `set -e`
  command-substitution behavior.

Local diagnostics against the saved x86-64 APE from GitHub Actions run
`49201729101` first reproduced the Windows empty-read behavior
(`count=0, feof=1, errno=2`) and established the stream-side workaround. GitHub
Actions run `49226039550` then rebuilt the current candidate and qualified the
same x86-64 APE on `ubuntu-24.04`, `windows-2025`, and `macos-15-intel`.
Each host reports `FEATOOL_BRIDGE_TRANSPORT:popen2=pass` together with the
numerical-runtime, reduced FEATool contract, and static-DLD sentinels. The first
Windows attempt stopped before the bridge check because the unchanged local
HTTPS fixture did not publish its ephemeral port within the polling window;
rerun attempt 2 passed that fixture and the bridge without a code change.

The companion/adapter implementation gate is therefore open. The next runtime
slice is the exact built-in marker `__featool_cosmopolitan_runtime__()` returning
`featool-cosmopolitan-1`, followed by the frozen framed companion protocol and
the `pyengine` transport split described above.

The marker and stripped-FEATool support closure are now qualified as well.
Marker run `49259121915` passed Windows, Linux, and Intel macOS with the exact
`featool-cosmopolitan-1` value. Strict support-artifact run `49290884502`, at
commit `7f31d3c5e`, then required the support directory to contain exactly
`SHA256SUMS` plus the seven approved scripts, with exactly seven named checksum
entries and no unmanifested file, directory, link, or special entry. The
Linux and Intel-macOS logs both emitted
`FEATOOL_OCTAVE_SUPPORT_ARTIFACT=pass files=7`; Windows passed the equivalent
PowerShell directory and manifest checks before continuing. All three hosts
also emitted the exact runtime-marker and `FEATOOL_BRIDGE_TRANSPORT:popen2=pass`
sentinels. The qualified `octave-cli.com` SHA-256 is
`df6020dcd0e519620eb12f65a5273160028400f38fa18d64774ab145a8205721`,
and the seven-file `SHA256SUMS` SHA-256 is
`d3a3d366f969390ab57b2d4f07f03351d8706525cf5bc31f4a90b6b03bf51b3c`.
Attempt 1 had only a transient ibiblio f2c download outage; the failed-job
rerun passed without a code change. This closes the Cosmopolitan-side support
gate for Milestone 9; the remaining path is the private cp314 companion package
and exact-APE FEATool adapter integration on the required native hosts.

The exact-APE host-gate harness is now prepared for that next qualification
step. It binds each declared target to the native x86-64 host and to both
composed-runtime provenance files, stages the current FEATool app/Python source
with that runtime under the same `_assets/bin/pyrt/<target>` layout used by
`pyengine`, preserves runtime symlink topology, and launches the APE with
`--no-init-path`. The deterministic gates cover STOP/CLEAR same-child reuse,
changed-option rejection, ordinary backend-error reuse, zero/two-output
callbacks, the dedicated two-output FES replay dispatcher branches, a modal
idle period longer than the 30-second partial-frame deadline, progress operation
sequencing, representative value-codec roundtrips, strict response/callback
schema failures, live partial-header and partial-payload deadlines,
write/child/init failure, and the Windows transient empty-read case. The final
sentinel is deliberately `FEATOOL_PYRUNTIME_HOST_GATES`: these fixture-backed
checks qualify framed host/adapter semantics but do not substitute for the
separate real-Tk modal/progress/FES acceptance run. Neither gate can execute on
all three hosts until the current private PyRuntime and FEATool source is made
available to native CI.

The separate production-Tk gate is now implemented as
`test/run_featool_pyruntime_real_tk_integration.py` plus
`test/featool_pyruntime_real_tk_integration.m`. It starts the real GUI-enabled
companion, exercises the actual Tk progress service, then runs a deterministic
`DlgExpr` FES replay through the real modal `wait_window` path while requiring
the FEATool lifecycle callback and same-child ownership. A local Windows run
against the qualified Milestone 9 APE/support artifact and the qualified real
cp314/Nuitka package emitted both `FEATOOL_PYRUNTIME_REAL_TK=pass` and
`FEATOOL_PYRUNTIME_REAL_TK_GATES=win-x64:pass`. Linux and Intel-macOS native
evidence remain required before Milestone 9 is closed.

## Milestone 10: AArch64 and one-file packaging

Only after x86-64 Linux+Windows functionality is stable, run the same x86-64
artifact on Intel macOS. This separates XNU portability issues from AArch64
issues and helps detect Linux/Windows-specific assumptions in the runtime shim.

Then:

1. qualify the existing x86-64 APE on Intel macOS when a suitable runner is
   available;
2. build every static dependency for AArch64 using Cosmopolitan's AArch64
   compiler;
3. remove x86-specific assumptions such as SSE2-only FFTW configuration and
   x86-only OpenSSL/OpenBLAS settings;
4. build an AArch64 Octave image;
5. qualify it on Linux AArch64 and macOS Apple Silicon;
6. combine x86-64 and AArch64 executables with `apelink`;
7. embed the architecture-independent `.m` and data files in APE `/zip` when
   practical; retain a small adjacent runtime tree only if ZIP-backed lookup
   exposes a concrete Octave compatibility problem.

Acceptance criteria:

- one artifact selects the correct machine image on supported hosts;
- the same FEATool contract passes on every claimed architecture/OS pair;
- packaging is reproducible and does not duplicate architecture-independent
  assets unnecessarily.

## Test matrix

The POC should grow through the following gates instead of enabling every host
immediately:

| Gate | Linux x86-64 | Windows x86-64 | macOS x86-64 | Linux AArch64 | macOS AArch64 |
| --- | --- | --- | --- | --- | --- |
| Hello-world APE | required | required | later | later | later |
| Static Octave core | required | required | later | later | later |
| Reduced FEATool contract | required | required | later | later | later |
| Full non-MEX headless contract | required | required | required before AArch64 | later | later |
| Fat APE qualification | required | required | optional | required | required |

Use GitHub-hosted runners where available. Keep a native build comparison job so
the experimental contract can be checked against the already qualified Octave
behavior.

## Reduced POC contract

Create a Cosmopolitan-specific wrapper around the existing contract rather than
forking its numerical logic unnecessarily. The first useful gate should run:

- sparse FEM stationary solve;
- backward-Euler transient solve;
- sparse Newton solve;
- MAT-v7 persistence;
- runner path/environment/temp/diary primitives;
- cleanup-on-error behavior;
- external-process behavior.

Initially skip:

- generalized eigen / `eigs` until ARPACK is available;
- packaged MEX;
- FFTW/HDF5/Qhull/curl probes until those dependencies are ported.

As each dependency milestone completes, remove the corresponding skip and use
the original contract tolerances wherever possible.

## Reduced-runtime qualification and viability checkpoint

The reduced-runtime checkpoint is complete as of 2026-12-13. GitHub Actions
run `49086152313`, built from commit `be2ebc2`, produced one Linux-built x86-64
APE with SHA-256
`dad7974343d96da6e8571fd0b40f113282871aea5ef52221a8efd5d2c51ae4ec`.
The identical artifact passed `featool_runtime_contract('cosmopolitan-reduced')`
under `--no-init-path` on `ubuntu-24.04`, `windows-2025`, and
`macos-15-intel`. The Windows result includes both captured and uncaptured
`system()` execution, a helper path containing spaces, an argument containing
spaces, stdout capture, and exact propagation of helper exit code 7.

The qualified APE is 41,132,032 bytes (39.227 MiB). Indicative Windows-host
measurements used independent processes with `OCTAVE_HOME`, `OCTAVE_EXEC_HOME`,
and `OCTAVE_PATH` cleared and the same no-init flags as the qualification jobs.
Two five-process startup samples produced APE medians of 0.04728 s and 0.04283 s
versus native GNU Octave 11.3.0 medians of 0.10415 s and 0.10911 s on the same
host. The repeatable `test/cosmopolitan_viability_probe.m` benchmark assembles a
300-by-300 five-point sparse Poisson problem (90,000 unknowns, 448,800 nonzeros)
and times one direct solve per process. The first five-process sample measured
0.518853 s for the APE versus 0.225223 s native; an independent repeat measured
0.535043 s versus 0.194468 s. The observed sparse slowdown is therefore roughly
2.3-2.8x in this conservative generic build. The APE residual was 4.547e-12
versus 1.455e-11 natively, both comfortably below the probe's 1e-8 acceptance
threshold.

The maintenance surface is still concentrated rather than a broad Octave fork.
The active source-rewrite stage now touches 18 Octave source/configuration files:
`configure.ac`, `m4/acinclude.m4`, generated `configure`, `f77-fcn.h`,
`oct-convn.h`, `oct-specfun.h`, gnulib's locale-name helper, the signal
helper, `interpreter.cc`, `oct-procbuf.cc`, `octave-popen2.c`, `oct-sysdep.cc`, and
`toplev.cc`, plus `libinterp/module.mk`, `libinterp/dldfcn/module.mk`, generated
`Makefile.in`, `libinterp/mk-builtins.pl`, and `defun-dld.h` for selective static
DLD registration. The documented upstream Octave patch is 609 insertions and 48
deletions across those 18 files; the Windows process portion still accounts for
489 insertions and 11 deletions across four files. The full experimental branch
also contains CI, documentation, contract tests, and dependency probes, so
repository diff size is not a useful proxy for the upstream maintenance burden.

Build provenance is sufficient for this gate: the core artifact records exact
Octave and Cosmopolitan versions/source hashes, PCRE2 10.49, zlib 1.3.2,
FFTW 3.3.10, HDF5 1.14.6, Qhull 8.0.2, OpenSSL 3.0.22, curl 8.23.0,
RapidJSON 1.1.0, fast_float 9.0.0, compiler identities, and content hashes for
OpenBLAS, ARPACK, libf2c, SuiteSparse_config, AMD, UMFPACK, the staged `eigs.m`,
the reduced contract, and the static-DLD probe. Milestone 8 now completes the
demand-driven optional dependency closure without adding interactive terminal
libraries or reopening arbitrary dynamic loading. The current decision is
therefore **go for Milestone 9, FEATool bridge strategy**. The observed
2.3-2.8x sparse-solve slowdown remains a performance risk rather than an
accepted production target; performance tuning can stay separate from the next
functionality experiment.

## Reproducibility and evidence

Every POC build should record:

- GNU Octave source URL and SHA-256;
- exact Cosmopolitan git revision;
- patch-series SHA-256 or committed patch identity;
- compiler/linker version output;
- static dependency versions and configure/build flags;
- produced executable SHA-256 and size;
- host OS/architecture for every qualification run;
- reduced/full contract results.

Do not make reproducible archive byte identity a POC prerequisite. First prove
that the same source/toolchain inputs produce working binaries; tighten binary
reproducibility after the architecture is viable.

## Decision gates

Continue beyond the core interpreter only if all of these are true:

- Octave can be kept on a small, reviewable static-mode patch series;
- the same x86-64 APE runs correctly on Linux and Windows;
- core path/process differences can be handled with a maintainable runtime
  portability layer;
- BLAS/LAPACK and SuiteSparse can be built without an unportable host runtime.

Continue toward full FEATool parity only if:

- sparse solve performance is acceptable for representative FEATool models;
- an ARPACK/eigensolver solution passes the existing numerical tolerance;
- required former `.oct` functions can be statically registered cleanly;
- the FEATool bridge has a maintainable static or out-of-process replacement.

Stop the experiment and retain the current native per-platform runtime strategy
if the port requires large invasive Octave changes, introduces significant
numerical regressions, or depends on a custom runtime whose maintenance cost is
greater than the distribution simplification gained from APE.

## First implementation slice

The first code change after this plan should be intentionally small:

1. pin Cosmopolitan and add a hello-world APE CI job for Linux and Windows;
2. independently prove static BLAS/LAPACK and minimum SuiteSparse linkage with
   tiny Cosmopolitan C/C++ programs, using a no-Fortran-runtime path where
   possible;
3. add an Octave patch series containing only the static-configure and
   no-dynamic-loader changes;
4. configure Octave with nearly all optional numerical/DLD dependencies disabled;
5. produce `octave-cli` and run `disp(1+1)` plus a small `.m` script on Linux;
6. run the exact same executable on Windows;
7. document every compile/link failure before broadening the dependency set.

That slice answers the most important unknown first: whether the Octave
interpreter itself can live comfortably inside Cosmopolitan's static execution
model. The early numerical spike only proves candidate library ABIs in isolation;
integration of those libraries into Octave should begin only after that result is
positive.
