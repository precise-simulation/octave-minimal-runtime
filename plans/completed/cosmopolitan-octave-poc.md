# Cosmopolitan headless Octave proof of concept

## Objective

Determine whether GNU Octave 11.3 can be adapted into a useful standalone
Cosmopolitan executable that runs the repository's source-independent runtime
contract on multiple operating systems without a host Octave installation.

The proof of concept is successful when one x86-64 Linux-built APE runs on
Linux, Windows, and Intel macOS; passes the numerical, persistence, process,
network, and static-module gates; and can communicate with a host-native GUI
companion without linking host GUI libraries into the APE.

This repository owns only the standalone runtime and its public qualification
fixtures. Application-specific source, private runtime packages, and external
product adapters are outside this plan and are not qualification inputs.

A single physical file is not required during the portability phase. The APE may
use adjacent architecture-neutral `.m` and data files until one-file packaging
is qualified separately.

## Porting model

Cosmopolitan APE programs are statically linked and do not provide a portable
DSO mechanism suitable for ordinary Octave `.oct` or MEX loading. The port uses
an explicit static-Octave mode:

```text
Cosmopolitan APE executable
  + Octave interpreter and liboctave linked statically
  + required numerical and I/O libraries linked statically
  + selected former DLD functions registered as built-ins
  + checksummed Octave .m/data files beside the executable
  + optional host-native companion reached through a child-process channel
```

The generic runtime contract remains `test/octave_runtime_contract.m`. The
Cosmopolitan build may adapt implementation details needed to execute that
contract under `--no-init-path`, but it must not introduce an application-specific
contract fork.

## Current status

- Milestones 1-8: complete on x86-64.
- Milestone 9: complete on x86-64; persistent companion transport and the
  repository-owned Tcl/Tk native-companion gate are qualified on Linux and
  Intel macOS.
- Milestone 10: complete. The AArch64 toolchain, hello path, f2c closure,
  OpenBLAS/LAPACK, SuiteSparse/UMFPACK, and ARPACK are qualified on Linux
  AArch64. Workflow run `50211621596` qualified the Linux AArch64 Octave core,
  Apple Silicon replay, and rebuilt x86-64 core after the signal-watcher fix.
  Workflow run `50241164244` qualified the embedded `/zip` fat APE on Linux,
  Windows, Intel macOS, and Apple Silicon with adjacent `.m` and `.tcl` files
  removed.

## Milestone 1: toolchain and hello-world APE — complete

Pin the Cosmopolitan toolchain, build an x86-64 hello-world APE, run it on the
Linux build host, and run the exact same bytes on Windows. Record toolchain,
source, artifact, and host provenance.

## Milestone 2: static Octave core — complete

Build the Octave interpreter without shared libraries or dynamic module loading.
The static build must start under `--no-init-file --no-site-file --no-init-path`,
execute built-ins, and preserve a clear error path for unsupported arbitrary
`.oct` and MEX loading.

## Milestone 3: runtime OS abstraction — complete

Qualify file/path handling, process creation, quoting, captured and uncaptured
`system()` calls, exit status, pipes, signal fallback, and temporary-file
behavior across Cosmopolitan hosts. Windows uses the dedicated spawn path and
host-path translation only at process boundaries.

## Milestone 4: minimum numerical stack — complete

Provide the static numerical closure needed by the generic runtime contract:
OpenBLAS C BLAS/LAPACK, f2c-translated Fortran support, SuiteSparse_config, AMD,
and UMFPACK. Sparse stationary, transient, and nonlinear solves must pass with
portable ABI checks and no host Fortran runtime dependency.

## Milestone 5: persistence and runner primitives — complete

Qualify MAT-v7 persistence, JSON encode/decode, ordinary file publication,
runner state restoration, diary behavior, cleanup on error, and external-process
status propagation under the exact APE.

The reduced-runtime checkpoint was qualified by workflow run `49086152313`.
The recorded x86-64 APE was 41,132,032 bytes and passed the runtime contract on
Linux, Windows, and Intel macOS. The separate sparse viability probe remains a
performance diagnostic rather than a release-performance claim.

## Milestone 6: ARPACK and generalized eigen solves — complete

Build the serial ARPACK closure through the same f2c ABI, stage Octave's `eigs.m`
wrapper beside the APE, and require the generalized-eigen runtime-contract case
to pass on all three x86-64 hosts.

Workflow run `49109447117` qualified this milestone. The exact APE passed the
generalized-eigen case and complete standalone runtime contract on Linux,
Windows, and Intel macOS.

## Milestone 7: statically registered DLD functions — complete

Register selected former DLD functions directly in the static symbol table only
when required. The qualification case uses `gzip`, which reuses the already
linked zlib closure. Arbitrary `.oct` and MEX files must continue to fail with
the static-build diagnostic.

Workflow run `49118748645` qualified the selective registration mechanism on
Linux, Windows, and Intel macOS.

## Milestone 8: optional dependency parity — complete

Add only the headless optional dependencies exercised by the generic numerical
qualification:

- FFTW double and float static libraries;
- HDF5 C core with external plugin loading disabled;
- Qhull reentrant static library plus selected geometry DLD registrations;
- static curl with file/HTTP/HTTPS support;
- static OpenSSL with modules, DSO loading, engines, and autoloaded configuration
  disabled.

The integrated numerical gate covers FFT, HDF5 roundtrip, convex hull and
Delaunay operations, file URL reads, HTTPS through a local test CA/server, the
standalone runtime contract, and static-DLD behavior. Runtime traces reject host
copies of the bundled numerical/TLS dependencies.

Workflow run `49188262038` built the qualified candidate and run `49191687879`
completed the cross-host qualification. The recorded APE was 53,198,848 bytes.

## Milestone 9: generic host-native companion and Tk — complete

Milestone 9 is source-independent. It qualifies two runtime capabilities:

1. a persistent bidirectional child-process transport driven by the exact APE;
2. a real host-native Tcl/Tk companion reached through that transport boundary.

### Persistent companion transport

`test/cosmopolitan_companion_transport.m` uses Octave `popen2()` to keep one
child alive for multiple request/reply exchanges and one child-to-parent callback
roundtrip. The transport must verify malformed-frame rejection, bounded reads,
child exit status, and EOF. The success sentinel is:

`COSMOPOLITAN_COMPANION_TRANSPORT:popen2=pass`

The Cosmopolitan process implementation uses `posix_spawnp()` on every host and
socketpair-backed stdin/stdout channels for persistent full-duplex traffic. On
Windows, the spawn boundary translates only the executable spelling required by
the native process API and preserves Octave's public path behavior elsewhere.
Transient empty reads while the child is alive are handled by bounded retry;
true EOF is accepted only after the child has been reaped.

### Native Tcl/Tk companion

`test/cosmopolitan_native_tk_companion.tcl` is a repository-owned native host
fixture. It loads the host Tk implementation, withdraws the root window, creates
and updates real Tk widgets, performs a bounded modal event cycle, handles one
synchronous callback exchange, and exits deterministically.

`test/cosmopolitan_native_tk_integration.m` launches that fixture from the exact
APE with `popen2()`. It requires one stable child identity through ping, widget
creation/update, callback, modal processing, teardown, `waitpid()`, and EOF. The
success sentinel is:

`COSMOPOLITAN_NATIVE_COMPANION_TK=pass`

CI qualification is required on:

| Host | Runner | Native GUI input |
| --- | --- | --- |
| Linux x86-64 | `ubuntu-24.04` | public `tcl`, `tk`, and `xvfb` packages |
| Intel macOS | `macos-15-intel` | native Tcl/Tk, with public Homebrew `tcl-tk` fallback |

The companion files are copied into the checksummed Octave-core artifact so the
host jobs consume the exact scripts produced by the build. No private download,
secret, external application checkout, or separate runtime package is required.

Milestone 9 closes when both required hosts emit the exact native-companion
sentinel while the existing runtime-contract, numerical, static-DLD, and native
dependency-trace gates remain green.

Workflow run `49531226867` at commit `e0c87ba35` closes Milestone 9. The exact
53,202,944-byte x86-64 APE has SHA-256
`c61a5a4e27f98fa0a8ad197badb160803f44e44118b0bbc78324302395a5f484`.
The core build emitted `COSMOPOLITAN_COMPANION_TRANSPORT:popen2=pass` and
`OCTAVE_RUNTIME_CONTRACT=pass`; the normal Linux, Windows, and Intel-macOS core
replays also passed. The Linux native-companion job loaded Tcl/Tk 8.6.14 under
Xvfb and emitted `LINUX_COSMOPOLITAN_NATIVE_COMPANION_TK=pass`. The Intel-macOS
job loaded Tcl/Tk 9.0.4 and emitted
`MACOS_COSMOPOLITAN_NATIVE_COMPANION_TK=pass`. A byte scan of the qualified APE
also found none of the removed application/runtime identifiers.

## Milestone 10: AArch64 and one-file packaging — complete

After x86-64 Milestone 9 closes:

1. build every static dependency with Cosmopolitan's AArch64 compiler;
2. remove x86-only assumptions from FFTW, OpenSSL, OpenBLAS, and local patches;
3. build an AArch64 Octave image;
4. qualify it on Linux AArch64 and macOS Apple Silicon;
5. combine x86-64 and AArch64 linked ELF images with `apelink`;
6. embed architecture-independent `.m` and data files in APE `/zip` where
   practical;
7. keep an adjacent data tree only if ZIP-backed lookup exposes a concrete Octave
   compatibility problem.

Acceptance requires one artifact to select the correct machine image and the
same standalone runtime contract to pass on every claimed OS/architecture pair.

The first AArch64 qualification slice is complete. Workflow run `49541157955`
proved the native Linux AArch64 hello image, f2c/libf2c closure,
OpenBLAS/C-LAPACK, SuiteSparse_config/AMD/UMFPACK, and ARPACK probes. The ARM
image path retains a stripped ELF machine image for Cosmopolitan's ARM loader
and later `apelink`; x86-64 retains the established raw APE image conversion.
The follow-up run `49542052253` also replayed the exact Linux-built AArch64
hello image successfully on Apple Silicon. The AArch64 Octave-core and optional
dependency closure is complete, and Workflow run `50211621596` qualified the
rebuilt Linux and AArch64 core closures plus the Apple Silicon replay after the
signal-watcher shutdown fix.

Workflow run `50239709165` reused those qualified core artifacts and completed
the first `apelink` fat-APE build. The resulting `octave-cli-fat.com` passed the
standalone runtime contract on Linux. Cross-host fat-APE replay now includes
Linux, Intel macOS, Apple Silicon, and Windows matrix jobs.
The combined APE now appends the architecture-neutral `.m` and `.tcl`
qualification files with `zip -A`; replay jobs remove adjacent copies and load
the contract through `/zip`, proving one-file script lookup.
Workflow run `50241164244` qualified this embedded payload across Linux,
Windows, Intel macOS, and Apple Silicon.

## Qualification matrix

| Gate | Linux x86-64 | Windows x86-64 | macOS x86-64 | Linux AArch64 | macOS AArch64 |
| --- | --- | --- | --- | --- | --- |
| Hello-world APE | required | required | observed | pass | pass |
| Static Octave core | required | required | required | pass | pass |
| Standalone runtime contract | required | required | required | pass | pass |
| Numerical/optional dependency parity | required | required | required | pass | pass |
| Persistent companion transport | required | required | required | pass | later |
| Native Tcl/Tk companion | required | not required for M9 closure | required | later | later |
| Fat APE qualification | required | required | optional | not separately gated | pass |

The sparse Poisson probes are gated on the Linux, Windows, Intel macOS,
Apple Silicon, and fat-APE replay jobs.

## Repository boundary and acceptance rules

- The Cosmopolitan work must remain independent of application source.
- Qualification inputs must be repository files, pinned public source archives,
  or public/system packages explicitly installed by the workflow.
- The same checksummed x86-64 APE must be used for cross-host qualification.
- No ambient Octave installation may satisfy runtime tests.
- Arbitrary dynamic `.oct`/MEX loading remains unsupported unless a later
  milestone explicitly qualifies a portable loader design.
- Host-native companion libraries stay outside the APE and must not appear in
  the APE's native dependency trace.
- New optional libraries are added only for a concrete generic runtime behavior
  covered by an acceptance test.

## Known risks

Sparse performance under Cosmopolitan improved after enabling CHOLMOD: Linux
benchmarks in workflow runs `50296854793` and `50307672517` measured symmetric
Poisson solves faster than native Octave. A Windows confirmatory benchmark in
workflow run `50729751881` of the exact CHOLMOD-enabled APE from run
`50301938284` against the packaged native Windows Octave 11.3.0 runtime from run
`49524550845` measured a symmetric Poisson median of `0.140 s` versus `0.138 s`
native and an unsymmetric median of `0.856 s` versus `0.781 s` native over five
samples. The earlier 2.3-2.8x Windows samples were the pre-CHOLMOD UMFPACK
fallback for the symmetric solve; Windows sparse performance is now comparable
to native Octave, with the ~10% unsymmetric difference consistent with OpenBLAS
versus Intel MKL BLAS.

The source adaptation is deliberately narrow and tied to the pinned Octave and
third-party versions. Every scripted rewrite must assert the exact expected
source form so upstream drift fails before compilation.

AArch64 may require separate numerical-library configuration and additional
Cosmopolitan compatibility work. It remains outside the x86-64 Milestone 9
closure.
