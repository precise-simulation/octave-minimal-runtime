# Cosmopolitan proof-of-concept support

This directory contains the implementation slices from
`plans/in-progress/cosmopolitan-octave-poc.md`: a reproducible Cosmopolitan
toolchain bootstrap, dependency qualification ladder, and static Octave core.
The scripts default to `COSMO_ARCH=x86_64`; Milestone 10 also qualifies
`COSMO_ARCH=aarch64` on native Linux ARM runners.

The follow-on investigation into portable user-supplied `.oct` and MEX modules
is tracked in
[`plans/in-progress/cosmopolitan-dynamic-modules.md`](../../plans/in-progress/cosmopolitan-dynamic-modules.md).
The current APE intentionally rejects arbitrary dynamic modules; Cosmopolitan's
host-native `cosmo_dlopen()` API is not assumed to provide ordinary Octave
extension compatibility.

`build_dlopen_probe.sh` isolates the host-loader symbol boundary on Linux
x86-64. It builds one self-contained host DSO and another DSO that imports a
symbol exported by the APE. With the pinned Cosmopolitan 5.0.0 toolchain, the
self-contained DSO loads and executes; the importing DSO segfaults during
`RTLD_NOW` loading, while `RTLD_LAZY` loads it but segfaults when the unresolved
APE symbol is called. The probe runs in the dedicated
`cosmopolitan-dlopen-investigation.yml` workflow. It does not enable Octave's
dynamic loader or change the current static-DLD qualification.

The same investigation includes a separate-process extension prototype:
`extension-worker.c` is built as a portable APE and called through
`cosmopolitan_extension_session.m` (`open`, `call`, `close`). The
`cosmopolitan_extension_call.m` convenience wrapper opens a fresh session for
one operation. The API slice supports finite real single/double scalars and
arrays of up to eight elements using binary64 text frames, with `ADD_ONE`,
`IDENTITY`, `ADD_ONE_ARRAY`, and `MATRIX_SQUARE_2X2` operations. The last
operation is a real numerical extension: it validates a four-element
column-major 2-by-2 matrix, computes its square, and rejects wrong shapes and
non-finite results. The wrapper rejects integer
classes, bounds request/reply frames, checks child exit/reaping, and preserves
a session after structured worker errors. It is an explicit RPC extension
interface, not a binary `.oct`/MEX loader. The scalar
and small-array version passed the same-worker cross-host qualification with
the Octave core APE on Linux, Windows, and Intel macOS. The persistent-session
version also passed the same three-host qualification in workflow run
`50957242704`, and the error-recovery plus nontrivial matrix-square slice
passed in run `51897074516`.

The toolchain is pinned to Cosmopolitan `5.0.0`, tag commit
`a520dc7b7eab5cda8fbd7eb6245d66cf59005b13`. The corresponding upstream
`cosmocc-5.0.0.zip` release asset is verified against SHA-256
`a452a98100902479a8f36eda9c2b5f99556784127799609b01bb4cffc345efe0`
before extraction.

`arch.sh` maps the selected architecture to Cosmopolitan's architecture-specific
compiler and binutils prefixes. On x86-64, `build_hello.sh` preserves the
existing raw-APE conversion with `objcopy -O binary`. On AArch64, it preserves a
stripped ELF machine image, which Cosmopolitan's AArch64 loader executes and
which can later be supplied to `apelink`. The workflow runs each image on its
native Linux build host; x86-64 is replayed on Windows and AArch64 is replayed
on Apple Silicon with the loader source shipped by the same pinned toolchain.

For targeted requalification, manual workflow dispatches can reuse qualified
artifacts by run ID. `qualified_artifacts_run_id` and
`qualified_octave_core_run_id` cover the x86-64 dependency/core chain;
`qualified_aarch64_artifacts_run_id` and
`qualified_aarch64_octave_core_run_id` provide the equivalent AArch64 path.
Ordinary push runs still rebuild the complete dependency chain.

To reproduce the Linux half locally:

```sh
bash util/cosmopolitan/build_hello.sh /tmp/cosmopolitan-octave-poc
```

The output APE and its SHA-256 file are written under `out/`; build evidence is
written under `evidence/`.

`build_openblas_probe.sh` implements the first numerical dependency spike. It
uses the repository-pinned OpenBLAS 0.3.34 source with `NOFORTRAN=1`,
`NO_SHARED=1`, threading disabled, and an explicit architecture target:
`TARGET=GENERIC` on x86-64 and `TARGET=ARMV8` on AArch64. The script first builds
OpenBLAS's normal static `libs` target, then explicitly builds its `netlib`
target. This distinction matters: the initial `libs`-only feasibility build
provided `dgesv_` but not Octave's configure-time `cheev_` requirement. With
`NOFORTRAN=1`, OpenBLAS 0.3.34 sets `C_LAPACK=1` and uses the pre-generated f2c
C sources shipped in `lapack-netlib`, so the full LAPACK closure still requires
no Fortran runtime. The probe now requires `dgesv_`, `cheev_`, and `ilaenv_`,
runs a small linear solve and Hermitian eigenvalue check, and calls `ilaenv_`
with 32-bit f2c CHARACTER lengths before the LAPACK gate can pass.

OpenBLAS's Linux path includes SysV IPC headers even when shared-memory allocation
is not requested. Cosmopolitan does not provide `sys/shm.h`, so
`openblas-0.3.34-cosmopolitan.patch` makes the existing `NO_SYSV_IPC` guard cover
`sys/ipc.h` as well. The probe defines `NO_SYSV_IPC`, disables OpenBLAS warm-up
and affinity code, and makes the unused Linux NUMA placement helpers no-ops via
`NO_NUMA_SYSCALLS`. It uses the native host C compiler only for OpenBLAS build
helpers; all library and probe objects are still compiled with Cosmopolitan.

`build_suitesparse_probe.sh` reuses that exact Cosmopolitan OpenBLAS archive and
builds SuiteSparse 7.14.1 with the static dependency chain needed by Octave's
sparse solvers: `SuiteSparse_config`, AMD, CAMD, COLAMD, CCOLAMD, UMFPACK, and
CHOLMOD. Shared libraries, Fortran, OpenMP, CUDA, Python, and SuiteSparse demos
are disabled; UMFPACK is built with `UMFPACK_USE_CHOLMOD=ON`, matching native
SuiteSparse packaging. Two 2-by-2 sparse solves are linked entirely from those static libraries and
OpenBLAS: `umfpack-probe.com` and `cholmod-probe.com`. Each must recover
`[0.4; 0.6]` from the same matrix used by the LAPACK check.

`build_f2c_probe.sh` validates the Fortran strategy required by the static
Octave core. It pins Netlib's host `f2c` translator source and `libf2c` runtime,
plus the public-domain `fort77` 1.18 compiler driver. The translator itself is a
native build-host tool; `libf2c` and every translated Fortran object are built
with Cosmopolitan. Because the supported LP64 C targets use 8-byte `long` while
Octave and the selected BLAS ABI use 4-byte Fortran INTEGER values, the probe
applies the adaptation recommended by Netlib's `libf2c` README and uses `int`
for f2c's default INTEGER/logical/length typedefs. A small Fortran power function
is then translated, linked with `libf2c`, and executed as `f2c-probe.com`.

`build_arpack_probe.sh` extends that same f2c ABI to the repository-pinned
ARPACK-NG 3.9.1 source. The serial archive is built from 84 fixed-form sources:
`dbgini.f`, `staini.f`, all 68 `SRC/*.f` files, and the 14 utility routines
used by ARPACK's serial CMake target. Before translation, the staged copy receives
three narrow compatibility rewrites for Netlib f2c: 150 executable scalar array
constructors are reduced to their scalar values, 30 double-complex `AIMAG`
references become `DIMAG`, and three double-complex `CMPLX(...,
Kind=Kind(0d0))` expressions become `DCMPLX`. Exact rewrite counts are
asserted so upstream source drift fails before compilation. The normalized
sources are translated with `-R -Nn802` and compiled with `-fcommon`, matching
the f2c REAL-return and COMMON-block requirements already established for
Octave's bundled Fortran.

The resulting `libarpack.a` must export all six entry points referenced by
Octave's eigensolver implementation: `dsaupd_`, `dseupd_`, `dnaupd_`,
`dneupd_`, `znaupd_`, and `zneupd_`. Its undefined-symbol audit rejects
GNU Fortran and quadmath runtime dependencies. A standalone reverse-communication
probe links the archive with the already-qualified OpenBLAS/LAPACK and
`libf2c.a`, solves a small symmetric eigenproblem through `dsaupd_` /
`dseupd_`, and publishes the exact archive only after that APE succeeds.

`build_octave_core_probe.sh` is the first Milestone 2 build. The hosted workflow
first qualifies OpenBLAS/C-LAPACK, f2c, and ARPACK independently, then publishes
the exact static libraries, the qualified SuiteSparse_config/AMD/CAMD/COLAMD/CCOLAMD/UMFPACK/CHOLMOD payload,
host translator/driver, target `libf2c.a`, and `f2c.h` as artifacts. The Octave
job consumes those build products instead of rebuilding them, bootstraps only the
pinned Cosmopolitan compiler, builds repository-pinned PCRE2 10.49 and zlib as
static libraries, stages the pinned RapidJSON headers, and configures the pinned
Octave 11.3.0 source with shared libraries, dynamic module loading, GUI support,
and unrelated optional external libraries disabled. The accompanying
`octave-11.3.0-static-cosmopolitan.patch` documents the intended upstream
source changes at this stage. The build script applies the same edits as exact
source rewrites so an upstream source drift fails loudly instead of
fuzz-applying a patch.

Those exact rewrites preserve the release archive mtimes of `configure.ac` and
the generated `configure` script. Octave's release tarball ships its Autotools
inputs and generated files with matching timestamps; making `configure.ac`
newer causes `make` to try to regenerate `aclocal.m4` and `configure`. The
hosted image does not provide Octave's recorded `aclocal-1.18`, and regeneration
is unnecessary because the PoC patches both the Autoconf source and the shipped
generated script explicitly. The build checks the resulting timestamp ordering
before configuration so this cannot silently regress into a host-Autotools
dependency.

The same patch also aligns Octave's f2c hidden CHARACTER-length declarations
with the 32-bit `ftnlen` used by the adapted modern `f2c.h`. Upstream Octave's
f2c convention still declares that hidden length as `long`, matching historical
32-bit-long f2c platforms; on the 64-bit Cosmopolitan target the explicit `int`
declaration avoids relying on ABI register-width tolerance. ARPACK has a second
copy of that ABI declaration inside Octave's configure-time C++ self-test, so the
PoC applies the same `int` correction to `m4/acinclude.m4` and the shipped
generated `configure` script before enabling ARPACK.

Octave normally installs its BLAS/LAPACK `xerbla` error callback at interpreter
startup by looking up `octave_set_xerbla_handler` through `dynamic_library("")`.
That lookup is impossible in the intentional no-loader build and would abort
startup before even a builtin expression could run. In the no-loader case the
patch calls the already statically linked setter directly; shared builds retain
the upstream dynamic lookup path.

The static build also has a selective DLD-registration path. Octave's built-in
generator accepts explicit DLD function names, and only those names are emitted
into the startup symbol-table registry. Their existing `libinterp/dldfcn`
objects are linked directly into `liboctinterp`, while normal shared builds keep
the upstream module behavior. Milestone 7 qualifies this mechanism with `gzip`:
zlib is already part of the pinned core closure, so the registration path can be
exercised without adding a deferred optional dependency. `bzip2`, although it
shares `gzip.cc`, is deliberately not registered. The standalone runtime
contract itself has no DLD dependency; Qhull-backed geometry, FFTW, SUNDIALS,
audio, and other optional DLD families remain deferred until a concrete runtime
requirement needs them.

The static-DLD probe verifies that `gzip` reports as an Octave built-in and
performs real compression with no external `.oct` file. It also creates arbitrary
`.oct` and MEX files and requires Octave to reject both with the no-dynamic-loader
diagnostic, preserving the boundary between explicitly registered functions and
general module loading.

Milestone 8 adds only the optional dependencies exercised by the headless
numerical parity gate. FFTW 3.3.10 is linked as reduced static double and float
libraries. HDF5 1.14.6 is reduced to its C core and uses zlib; its external
plugin loader is disabled under Cosmopolitan and the resulting archive is
audited for dynamic-loader references. Qhull 8.0.2 contributes only the
reentrant static library plus the `convhulln` and `__delaunayn__` DLD objects;
their public `convhull`, `delaunay`, and `delaunayn` wrappers are staged beside
the APE with checksums. Voronoi remains outside the selected DLD registry.

The URL closure uses static curl 8.23.0 and OpenSSL 3.0.22. Curl retains the
FILE, HTTP, and FTP handlers and MIME support that Octave's core URL-transfer
code references, while unrelated protocols and external helper libraries are
disabled. OpenSSL is static with modules, DSO loading, engines, assembly, and
autoloaded configuration disabled, and its Cosmopolitan entropy path calls
`getrandom` directly. HTTPS qualification uses a generated local CA and server
certificate carried with the artifact and sets `CURLOPT_CAINFO` explicitly on
Linux, Windows, and Intel macOS. This avoids depending on host certificate
stores while still exercising a real TLS handshake through Octave `urlread`.
Readline/ncurses remain disabled because the current runtime contract is
headless and does not need interactive line editing.

For configure and the final link, `FLIBS` is preseeded to the exact target
`libf2c.a -lm` pair. This prevents Autoconf's generic Fortran-runtime discovery
from injecting a host compiler runtime or host library search path into the
Cosmopolitan link while still letting Octave exercise libtool's F77 tag for its
bundled translated sources.

The configured Makefile and config header are audited before compilation:
`SHARED_LIBS` must be `no`, `STATIC_LIBS` must be `yes`, `FLIBS` must be the
target `libf2c.a -lm` pair, and neither dynamic-loader API macro may be defined.
X11 is explicitly disabled and `X11_LIBS` must remain empty. The major aggregate
link-dependency variables are also retained as evidence and rejected if they
contain host `/usr` library paths, shared-library suffixes, or X11 libraries.

The reduced build explicitly disables `qrupdate`. Octave 11.3's generated
configure script normally relies on the qrupdate Fortran probe to restore its
runtime Autoconf language state to C++ before the following SuiteSparse checks.
When qrupdate is disabled, that conditional probe is skipped even though the
generated SuiteSparse test programs still contain C++ `namespace` syntax; they
would otherwise be compiled as `conftest.c` with the C driver and reported as
missing libraries. The PoC restores the C++ configure language unconditionally
before SuiteSparse and verifies SuiteSparse_config, AMD, CAMD, COLAMD, CCOLAMD,
UMFPACK, and CHOLMOD explicitly before starting the long core compile.

The repository-pinned RapidJSON 1.1.0 headers need one compiler-compatibility
adjustment for the current Cosmopolitan GCC. `GenericStringRef` has immutable
`const` data members, but the 1.1.0 header still defines a copy-assignment
operator that assigns those members. The core build converts that impossible
definition into the private, non-defined assignment declaration used by patched
RapidJSON packages, then compiles a small `rapidjson::Document` probe before
starting Octave. Plain `jsonencode`/`jsondecode` are required by the reduced
contract; RapidJSON's optional `PrettyWriter` support is not part of this gate.

Cosmopolitan's C++ standard library currently does not provide floating-point
`std::from_chars`, which Octave uses when it is available. The core probe pins
and verifies `fast_float` 9.0.0, adds only its header directory to the target
include search path, and requires configure to define `OCTAVE_HAVE_FAST_FLOAT`.
This follows Octave's built-in header-only fallback instead of changing its
numeric parsing implementation.

The Octave probe caps PCRE2 and Octave builds at two parallel jobs. Earlier
composite runs spent roughly eight minutes rebuilding OpenBLAS before Octave's
configure phase and were terminated by the hosted runner before a useful
configure diagnostic was produced. Reusing the already-qualified dependency
artifacts removes that duplicate heavy phase while preserving the exact library
bytes that passed the Linux and Windows numerical gates.

The Octave configure and compile phases stream their output through `tee` while
also retaining complete evidence files. Hosted runs otherwise terminated the
silent, redirected configure process with exit 143 after roughly 90 seconds,
before Autoconf could finish or expose a real portability diagnostic.

Libtool's F77-tag setup also performs a static-link-flag capability probe even
when shared libraries are disabled. With `fort77` targeting Cosmopolitan, that
host-oriented probe does not terminate on the hosted runner. The core build
therefore pre-seeds the F77 PIC/static libtool cache entries: PIC is empty for
this target and the static-flag check is marked successful. Libtool's following
`-c -o` capability probe has the same host-oriented problem, so that cache entry
is also seeded as supported; `fort77` already demonstrated `-c -o` behavior in
the standalone f2c qualification job. This does not skip Octave's actual
Fortran integration check; the generated libtool driver still compiles
`d1mach.f` through `fort77` immediately after configure, and all final link
inputs remain the qualified Cosmopolitan `libf2c.a` and OpenBLAS archives.

After configure, the core probe also compiles Octave's bundled `d1mach.f`
through the generated `libtool --tag=F77` driver before starting the full core
build. This makes a libtool/f2c integration failure a distinct CI boundary
instead of burying it among hundreds of later compilation units. The smoke
command streams its libtool output, emits a heartbeat every 20 seconds, and has
an explicit 90-second timeout. Before that libtool check, the script translates
`d1mach.f` with the qualified host `f2c` and compiles the generated C directly
with Cosmopolitan GCC under the same `-O2 -ffast-math` backend profile.

That split probe exposed a libtool/fort77 interaction rather than an optimizer
failure. Libtool's F77 tag exports `CC` as the tagged Fortran compiler when it
invokes the compiler command, while `fort77` uses `CC` to choose the C compiler
for f2c's translated output. The result was recursive `fort77` invocation on
the generated `.c` file until the hosted job was terminated with exit 143. The
core build now uses a small generated F77 wrapper that resets `CC` to the pinned
Cosmopolitan C compiler before executing the qualified `fort77` driver. That C
backend also adds `-fcommon`, matching the tentative-definition semantics that
f2c-generated COMMON blocks expect.

The f2c path also uses `-R` for every Octave bundled-Fortran translation.
Without that option, f2c promotes Fortran REAL function returns to C `double`.
That is incompatible with the C-built OpenBLAS ABI, where `sdot_` returns a
`float`, and makes Octave abort its startup BLAS check before evaluating any
user code. The generated `fort77` wrapper injects `-R` directly into f2c
rather than adding it to `FFLAGS`: libtool assigns its own runtime-path meaning
to a top-level `-R` during F77 link steps. Before the long core build, the probe
translates Octave's `blas-xtra/xsdot.f` and requires the generated declaration
to be `extern real sdot_`; a promoted `doublereal` return fails immediately.
The libtool F77 compile smoke also verifies that the wrapper's actual f2c command
contains `-R`. Octave's normal `-O2` bundled-Fortran optimization profile is
otherwise retained.

Octave's vendored gnulib also needs one Cosmopolitan platform recognition
change. Cosmopolitan 5.0.0 provides `langinfo.h`, `NL_LOCALE_NAME`, and
`nl_langinfo_l`, but gnulib's locale-name implementation only selects that path
for Linux/musl. The PoC extends the same branch to `__COSMOPOLITAN__`, avoiding
gnulib's unsupported-platform `#error` without changing locale semantics.

Cosmopolitan's libc++ needs a static-build-specific adjustment when Octave is
compiled with Cosmopolitan's GCC wrapper. GCC cannot express libc++'s
`exclude_from_explicit_instantiation` attribute, so libc++ normally substitutes
`always_inline`. Large Octave translation units then hit hard GCC inliner errors
(`max-inline-insns-auto`, recursive inlining, and large-function growth). The PoC
patches the pinned libc++ `__config` so Cosmopolitan GCC leaves that fallback
empty for this fully static build. Hidden visibility and libc++'s ABI tag remain
in place, while the pinned static libc++ archive supplies explicit
instantiations. C, C++, and translated Fortran remain on Cosmopolitan's
architecture-specific GCC wrappers at `-O2`.

Two small Octave source adjustments are needed only when the normally separate
libraries are folded into one static CLI. `oct-convn.h` defines `convert_enum`
in a header without `inline`, so both `liboctave.a` and `liboctinterp.a` provide
the same symbol at final link; the PoC marks that header function `inline`.
Cosmopolitan 5.0.0 also lacks the `erfcf` symbol referenced by Octave's float
wrapper, so that wrapper evaluates the available double `std::erfc` and casts
the result back to `float`.

On macOS, Cosmopolitan 5.0.0 does not implement the `sigtimedwait` syscall path
used by its `sigwait` wrapper. Octave normally starts a signal-watcher thread
that waits with `sigwait`; on XNU the wrapper returns `-1` with `errno` set to
`ENOSYS`, and Octave aborts at startup. The Cosmopolitan-only patch handles that
result at the actual `sigwait` call (and also accepts the POSIX-style direct
error number): when the wait reports `ENOSYS`, the already-unblocked watcher
thread waits with `pause()` instead. Cosmopolitan implements `pause()` on POSIX
hosts with a blocking `select()`, so the installed Octave signal handlers remain
active without requiring `sigtimedwait`. Targets where `sigwait` works keep
Octave's normal watcher path.

On Windows, the same APE must not enter Octave's normal Unix `fork()` process
path. The PoC detects the runtime host with `uname()` only inside
`__COSMOPOLITAN__` builds and uses `posix_spawnp()` with
`POSIX_SPAWN_USEVFORK` for captured and uncaptured `system()` calls. The
captured system path reproduces Octave's pipe redirection and closes inherited
procbuf descriptors in the child actions so EOF is not held open by unrelated
streams.

`popen2()` uses the spawn path on every Cosmopolitan host rather than retaining
Octave's `fork()` branch on Linux/macOS. Its two logical stdin/stdout channels
are backed by `socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC)` under
Cosmopolitan, with spawn `dup2` actions attaching the child endpoints to file
descriptors 0 and 1. This is required for the persistent companion transport:
Cosmopolitan's Windows anonymous `pipe()` path qualified for one-shot captured
processes but did not expose a flushed child stdout frame while the child stayed
alive. The socketpair path preserves Octave's parent-side nonblocking/read and
`waitpid()` API while providing live bidirectional exchange. On Windows the
spawn boundary also converts Cosmopolitan's `/C/...` executable spelling to
`C:/...` before `posix_spawnp()`; argv remains unchanged. The transport reads
socketpair data byte-by-byte rather than through `fgetl()`: on Cosmopolitan
Windows, an empty Octave stream read may set `feof()` while the peer is still
alive and may leave an unrelated stale `errno`. A live request therefore treats
an empty read as transient until its bounded timeout, while true EOF is checked
only after `waitpid()` has confirmed child exit.
The Windows shell is launched as `cmd.exe /d /s /c call
%OCTAVE_COSMO_COMMAND%`; the exact Octave command is carried in a private child
environment variable because Cosmopolitan's Windows argv serialization rewrites
embedded quotes when the command is passed naively as one `/c` argument. The
runtime also leaves the native Windows exit code undecoded rather than applying
POSIX `WIFEXITED`/`WEXITSTATUS` rules a second time.

Cosmopolitan continues to expose POSIX-style paths such as `/C/...` and `:` path
lists to Octave on Windows. `filesep()`, `pathsep()`, temp files, load paths, and
ordinary file I/O therefore stay unchanged. Only commands crossing the Windows
shell boundary translate drive-root path tokens from `/C/...` to `C:/...`.
Using `call` intentionally adds one `cmd.exe` parse pass; the standalone runtime
contract covers quoted helper paths, arguments containing spaces, stdout capture,
and exit-code propagation, but does not claim byte-for-byte equivalence for
pathological caret/percent command syntax.

The core probe intentionally avoids Octave's top-level `all` and install targets
because those still build the normal `.oct` DLD module set. Automake only
guarantees `BUILT_SOURCES` before the normal `all` target, so the probe first
adds an in-memory make rule whose sole prerequisites are `$(BUILT_SOURCES)` and
builds that prerequisite set. It then invokes `make src/octave-cli`. This
generates `octave-config.h`, libgnu, parser headers, and the other normal build
prerequisites without entering the DLD module set. File-based `.oct`/MEX loading
remains unsupported; Octave
already has a runtime error path for builds without a loader API.

The runtime checks use `--no-init-file --no-site-file --no-init-path` with
`OCTAVE_HOME`, `OCTAVE_EXEC_HOME`, and `OCTAVE_PATH` cleared so they do not rely
on an installed Octave tree or ambient host configuration. The first check
evaluates builtin `disp(1+1)`. Two additional builtin-only checks multiply small
dense matrices, exercising the BLAS Fortran-character ABI, and evaluate
`besselj(1,1)`, exercising Octave's f2c-translated bundled AMOS routines.

The build also writes `octave-m-script-probe.m` beside the APE and executes that
file by basename from the artifact directory. Command-line script execution is
direct and does not require the standard-library load path, so this proves the
interpreter can execute a real `.m` file without expanding the packaging scope.
The generalized-eigen milestone also stages the pinned upstream `eigs.m` beside
the APE. `eigs` is Octave's script-level public wrapper around the compiled
`__eigs__` primitive; staging this one script lets the deliberately
`--no-init-path` reduced artifact exercise the same public Octave API
without installing Octave's full script library. Its checksum is verified on
every qualification host.
The exact Linux-built APE, the checksummed staged scripts, and the checksummed
standalone runtime contract are then run through the core, BLAS, bundled-Fortran,
script, and reduced-contract probes on `ubuntu-24.04`, `windows-2025`, and the
x86-64 `macos-15-intel` runner. Each runner verifies the artifact checksums
before execution, so the cross-platform gate qualifies one identical APE rather
than separate platform builds.

The reduced-runtime checkpoint is qualified by workflow run `49086152313`. The
same 41,132,032-byte (39.227 MiB) APE with SHA-256
`dad7974343d96da6e8571fd0b40f113282871aea5ef52221a8efd5d2c51ae4ec`
passed `octave_runtime_contract()` on all three hosts,
including captured and uncaptured Windows process execution and exact propagation
of helper exit code 7. The reusable `test/cosmopolitan_viability_probe.m` builds
a 90,000-unknown, 448,800-nonzero five-point sparse Poisson system. This
checkpoint predates CHOLMOD support: two five-process Windows samples put the
Cosmopolitan sparse solve at roughly 2.3-2.8x the native Octave solve time while
retaining residuals below `1e-8`, and startup remained faster than native Octave
in both samples. Later CHOLMOD-enabled results below supersede that performance
gap. This is a go for the ARPACK/generalized-eigen feasibility experiment, not a
production-performance qualification.

The sparse-solver investigation found that the UMFPACK-only build lacked
CHOLMOD, so Octave warned that CHOLMOD was unavailable and fell back to UMFPACK
for the symmetric positive-definite Poisson solve. Enabling CHOLMOD changed the
workflow run `50296854793` benchmark median from `0.2691 s` (UMFPACK-only) to
`0.1067 s`, compared with `0.1612 s` native Octave, with residuals below `1e-8`.
The reusable `test/cosmopolitan_unsymmetric_sparse_probe.m` covers the
unsymmetric 90,000-unknown comparison path.

Rebuilding with `UMFPACK_USE_CHOLMOD=ON` in workflow run `50301938284` and
rerunning the sparse benchmark in run `50307672517` showed no material timing
change versus the CHOLMOD-enabled `UMFPACK_USE_CHOLMOD=OFF` core: the symmetric
Poisson median was `0.1877 s` for both builds (same-runner baseline `0.4394 s`,
native `0.2753 s`), while the 90,000-unknown unsymmetric sparse solve was
`1.0315 s` (`OFF`) and `1.0377 s` (`ON`), versus `1.0403 s` baseline and
`1.6906 s` native. UMFPACK's symbolic report on a non-banded unsymmetric test
system confirmed that both builds select `strategy: unsymmetric` and
`ordering used: colamd on A`, with the default `ordering: 1 AMD/COLAMD`; only
the compile-time banner changes from `compiled without CHOLMOD's ordering
options` to `compiled with CHOLMOD ordering options`. Octave does not set a
non-default UMFPACK ordering, so enabling the CHOLMOD ordering interface has no
effect on its default unsymmetric ordering path.

A Windows confirmatory benchmark in workflow run `50729751881` ran the exact
CHOLMOD-enabled `UMFPACK_USE_CHOLMOD=ON` core APE from workflow run `50301938284`
(SHA-256 `1c33e655f1859f5ccddb7d81d9a4ffdab3a67f2b2749f04aaeda683f7a605ca3`)
on a `windows-2025` runner beside the packaged native Windows Octave 11.3.0
runtime from run `49524550845`. Five interleaved samples per probe gave
symmetric Poisson medians of `0.140 s` (Cosmopolitan) and `0.138 s` (native),
and unsymmetric medians of `0.856 s` and `0.781 s`, with residuals within the
probes' `1e-8` gate. The earlier 2.3-2.8x Windows gap came from the pre-CHOLMOD
APE falling back to UMFPACK for the symmetric solve; with CHOLMOD linked,
Windows sparse solves are comparable to native Octave (the unsymmetric solve is
about 10% slower, consistent with OpenBLAS versus the native package's Intel
MKL BLAS).

The ARPACK/generalized-eigen checkpoint is qualified by workflow run
`49109447117`. Its 41,578,496-byte (39.652 MiB) APE has SHA-256
`3562e7130392079a373f3e56c2d2457c722200598078b0f95383476a294898ad`,
an increase of 446,464 bytes (0.426 MiB) over the pre-ARPACK runtime. The
qualified `libarpack.a` is 831,920 bytes with SHA-256
`44920ff32d828ce4026eb51b75c3f0abfaf29f14aad826d342c427523102a0d5`;
its undefined-symbol audit contains no GNU Fortran or quadmath runtime
dependency. The standalone ARPACK APE passed on Linux and Windows, and the
identical Octave APE then reported `OCTAVE_RUNTIME_CONTRACT:generalized-eigen=pass`
and `OCTAVE_RUNTIME_CONTRACT=pass` on Linux, Windows, and Intel macOS. The
staged upstream `eigs.m` has SHA-256
`7c602e52ab69605db09d11f0fcd40012d2e8a149fcb4c4df1a0d4b5e8d808d37`.
This completes the ARPACK milestone.

The static-DLD checkpoint is qualified by workflow run `49118748645` at commit
`67a7466`. The standalone runtime contract has no current `libinterp/dldfcn`
dependency, so `gzip` is used only to qualify the selective registration
mechanism without adding a new optional library; zlib is already part of the
core build. The same 41,598,976-byte (39.672 MiB) APE with SHA-256
`def239125bba8b69d4f9ec90ca9d4cb7f7eaca5ff963d31c461fbff43c3ef8b6`
reported `OCTAVE_STATIC_DLD:gzip=pass` and `OCTAVE_RUNTIME_CONTRACT=pass` on
Linux, Windows, and Intel macOS. That is 20,480 bytes (0.020 MiB) larger than
the Milestone 6 artifact. The static-DLD probe has SHA-256
`65ed4b31599101c10a21e21eb547b2c8b81e41ab24c8767601345c625c1d642c`.
It verifies that `gzip` is a built-in, performs real compression with no
external `.oct`, keeps `bzip2` out of the registry, and rejects arbitrary `.oct`
and MEX calls with the no-dynamic-loader diagnostic. This completes Milestone 7.

The demand-driven optional-dependency checkpoint is built by workflow run
`49188262038` at commit `5ff4492` and cross-host-qualified by run
`49191687879`. The same 53,198,848-byte (50.734 MiB) APE has SHA-256
`4095c0bd89ebe4196f40e333b11eb8b6eedd5b37163e9c83fe1d19ec8bfbec74`,
an increase of 11,599,872 bytes (11.0625 MiB) over Milestone 7. FFTW, HDF5,
Qhull, curl/file URL, and curl/HTTPS probes pass on Linux, Windows, and Intel
macOS, as do the integrated numerical-parity gate, standalone runtime contract,
static-DLD boundary probe, and `--strace` audits for host copies of
bundled native dependencies. The static-DLD probe has SHA-256
`54a7b77a8a13068b43a11572d867b02ce2fab38acbbe0ab3bb461bab1ffb0293`;
`cosmopolitan_numerical_runtime.m` has SHA-256
`6a6a3fae4d058585ff606236ded85235e0211d970a9ac9db9c9370f35a742329`.
Readline/ncurses remain disabled. This completes Milestone 8.

Milestone 9 qualifies a generic host-native companion boundary without adding
host GUI libraries to the APE. The portable process layer keeps `popen2()` on a
single persistent child and uses inherited stdin/stdout channels for multiple
request/reply exchanges plus one synchronous child-to-parent callback. The
transport gate requires deterministic protocol failure handling, child exit,
`waitpid()` status, and EOF on Linux, Windows, and Intel macOS.

The native-GUI gate is intentionally repository-owned and application-neutral.
`cosmopolitan_native_tk_companion.tcl` loads the host Tcl/Tk implementation,
creates and updates a real Tk widget tree, runs a bounded modal event cycle, and
stays in the same child process for the full exchange. The exact APE drives that
child through `cosmopolitan_native_tk_integration.m`. Linux qualification uses
the public distribution Tcl/Tk packages under Xvfb; Intel macOS uses the native
Tcl/Tk available on the runner, with a public Homebrew `tcl-tk` fallback when
needed. No private source tree or application runtime package is an input.

The APE remains statically isolated from host Tcl/Tk. Existing native dependency
trace gates still reject host copies of the numerical/TLS libraries, arbitrary
`.oct`/MEX loading remains rejected, and the GUI companion is observable only as
a spawned host process. The exact success sentinels are
`COSMOPOLITAN_COMPANION_TRANSPORT:popen2=pass` and
`COSMOPOLITAN_NATIVE_COMPANION_TK=pass`.

Milestone 9 is qualified by workflow run `49531226867` at commit `e0c87ba35`.
The exact 53,202,944-byte APE has SHA-256
`c61a5a4e27f98fa0a8ad197badb160803f44e44118b0bbc78324302395a5f484`.
The persistent companion transport and standalone runtime contract passed during
the Linux build; the same APE then passed the normal Linux, Windows, and Intel
macOS core replays. The native companion gate passed with Tcl/Tk 8.6.14 on Linux
under Xvfb and Tcl/Tk 9.0.4 on Intel macOS. The host-specific sentinels were
`LINUX_COSMOPOLITAN_NATIVE_COMPANION_TK=pass` and
`MACOS_COSMOPOLITAN_NATIVE_COMPANION_TK=pass`.

The combined fat APE embeds Octave's standard `scripts/` tree at
`/zip/share/octave/11.3.0/m` and is configured with `/zip` as its install
prefix. This makes the normal Octave function path available before user
startup files run, so a Windows-host `.octaverc` can call `fullfile` without
manually adding a path. The fat-APE replay creates a real user `.octaverc` and
checks that it calls `fullfile` successfully on Linux, Windows, Intel macOS, and
Apple Silicon. The embedded Octave script payload retains the upstream
`COPYING` license text; individual script copyright notices remain in place.
