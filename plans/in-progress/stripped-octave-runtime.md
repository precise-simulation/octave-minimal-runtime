---
kind: plan
title: Stripped standalone GNU Octave runtime
summary: Build, validate, and publish a minimal standalone GNU Octave 11.3.0 runtime with reproducible GitHub-hosted packaging and source-independent qualification.
area: deployment
priority: P2
depends_on: []
children: []
affected_files:
  - plans/in-progress/stripped-octave-runtime.md
  - util/build_octave_runtime.ps1
  - .github/workflows/build-windows-runtime.yml
  - README.md
---

## Goal and scope

Build, validate, and publish a substantially reduced standalone GNU Octave
runtime. The runtime must not include or require application source code,
application-specific Python runtimes, private qualification bundles, proprietary
helpers, or product installers.

The goals are to:

- reduce the upstream GNU Octave distribution to a deterministic runtime;
- keep the default headless profile free of Qt/Octave GUI, compiler/development
  files, documentation, and unrelated bundled packages;
- prove representative sparse numerical, persistence, process, launcher, and
  packaged MEX behavior using a source-independent contract;
- keep all application/product integration outside this repository and outside
  the runtime release artifacts.

## Repository and CI ownership

The canonical builder is `util/build_octave_runtime.ps1` in this repository.
It must support runtime-only packaging from a clean GNU Octave 11.3.0 Windows
distribution with no application checkout or private integration inputs.

The canonical hosted build runs on GitHub Actions `windows-2025`. It downloads
the official `octave-11.3.0-w64.7z`, verifies the pinned SHA-256 digest, runs
the archive's `post-install.bat`, generates the runtime, verifies the manifest,
archives the exact generated tree, and uploads it as a workflow artifact.

The hosted source workflow qualifies the two FFTW candidates with the
source-independent minimal suite in `test/octave_runtime_contract.m`. The suite
is installed and executed through the same `setup-windows` path used by
consumers, exercises representative sparse solver/runtime behaviors plus the
packaged MEX probe, and requires no application checkout or packaged Python runtime. The workflow
records evidence keyed by the exact manifest and runner-archive hashes and binds
that evidence to comparison and repeat-build records when reproducibility is
requested. Comparison evidence also records the exact manifest, gzip, and zstd
hashes it benchmarks; minimal-suite evidence is marked promotion-eligible only
when repeat-build verification is present.

## Baseline measurements

The installed GNU Octave 11.3.0 tree is approximately 2698.8 MiB. Most of that
installation is not required at runtime: it includes MinGW/MSYS2 compiler and
development files, headers, static libraries, Qt, documentation, and bundled
Octave Forge packages.

A historical headless sparse-solve workload loaded only 55 Octave-owned native
modules, with about 111 MiB of mapped module images. The module trace was used to guide
the investigation, but it is not used as the packaging algorithm because lazy
loading would make a trace-derived package fragile.

## Deterministic runtime builder

`util/build_octave_runtime.ps1` builds a Windows x64 headless runtime from a
clean GNU Octave 11.3.0 installation. The builder contains an explicit 54-file
native `bin` closure and copies the required core Octave function and `.oct`
trees before applying fixed pruning rules.

The builder removes:

- the Qt/Octave GUI by never staging it;
- compilers, headers, MinGW development support, and general MSYS2 tooling;
- Octave Forge `share/octave/packages` and `lib/octave/packages`;
- static `.a` and libtool `.la` development archives;
- Octave documentation, tests, notebooks, and related assets not needed by the
  deployed runtime.

It retains:

- `octave-cli.exe`;
- BLAS/LAPACK;
- SuiteSparse;
- ARPACK;
- FFTW;
- HDF5;
- Octave interpreter libraries;
- `liboctmex` and the MEX loader/API;
- core `.m` and `.oct` runtime files;
- runtime localization/fonts from the stock distribution;
- installed license files.

The builder verifies that the source is exactly GNU Octave 11.3.0, rejects
unsafe source/destination nesting, and writes a per-file SHA-256
`runtime-manifest.json`.

Validation is source-independent and runs through the packaged runner path with hostile init files and ambient runtime paths excluded. It exercises representative numerical, persistence, process, launcher, and packaged MEX behavior without any application checkout or private integration input.

## Runtime checkpoint

Two clean builder runs from
`C:\Program Files\GNU Octave\Octave-11.3.0` produced the same result:

- payload: 1,590 files;
- payload bytes: 131,169,579 bytes, approximately 125.1 MiB;
- manifest: approximately 412 KiB;
- total generated tree including manifest: approximately 125.5 MiB;
- manifest SHA-256 on both builds:
  `A16FDEB058BA65AC3B27E8214CCCE04E77AAB221FE514D3D78B5141B4A025F15`.

With the full Octave installation removed from `PATH`, the historical qualification workload used
55 modules from the generated runtime and zero modules from the full Octave
installation.

The measurements above are the historical installed-Octave checkpoint. The
canonical GitHub-hosted build from the pinned official archive is smaller.
Hosted run `45770870709` at commit `6cad911` passed twice on independent
`windows-2025` runner initializations with:

- headless payload: 1,589 files, 100,698,366 bytes (about 96.0 MiB), manifest
  SHA-256
  `874FC57B890A537300CBB05B323B73E4B71A73C39620170B2FB40424E33ABEDB`;
- Qt payload: 1,636 files, 181,986,202 bytes (about 173.6 MiB), manifest
  SHA-256
  `8018D391679965EA07EBB8569A379652685DCCAD1B5E3608D62D312FB4719570`;
- headless numerical probe with a minimal runtime/system `PATH`: pass;
- repeat-build manifest identity for both profiles within each run: pass;
- manifest identity across two fresh hosted runner initializations: pass;
- archive test, extraction, complete file-set/size/SHA-256 verification: pass;
- GitHub artifact publication for both profiles: pass.

The only cross-run difference found before this checkpoint was the first line
of `share/octave/site/api-v61/octave_packages`, where Octave's
`post-install.bat` writes the current UTC timestamp. Because the runtime
already removes all bundled `share/octave/packages` and `lib/octave/packages`
content, the builder now removes this stale package registry as well.

## Optional Qt graphics profile

The canonical hosted default is the 96.0 MiB headless profile. For consumers
that need native Octave figures, `plot`, or `waitbar`, the builder supports an
optional `-GraphicsSupport` switch.

This profile uses Octave's Qt graphics toolkit rather than FLTK. FLTK was also
investigated and needs only about 1.2 MiB of extra native libraries, but the
stock GNU Octave 11.3.0 Windows installation itself crashes during FLTK teardown
after creating plot/waitbar windows. Qt exits cleanly and is also required for
Octave's waitbar cancel-button implementation.

The Qt graphics profile adds only the runtime DLLs observed for
`octave.exe --no-gui` with `graphics_toolkit('qt')`, plus the Qt plugin
directories needed on Windows:

- `qt6/plugins/platforms`;
- `qt6/plugins/styles`;
- `qt6/plugins/iconengines`;
- `qt6/plugins/imageformats`.

It does not stage the Qt development headers, static libraries, tools, full
Octave IDE, or the rest of the Qt SDK.

The stock Octave `qt.conf` contains an absolute installation prefix, so it is
not copied. The builder generates a relocatable `bin/qt.conf` using
`Prefix=..` and `Plugins=qt6/plugins`; this prevents Qt from depending on the
source Octave installation after relocation.

A graphics-enabled build is generated with:

`powershell -ExecutionPolicy Bypass -File util\build_octave_runtime.ps1 -Destination C:\temp\octave_runtime_qt_generated -GraphicsSupport -Validate`

The measured graphics profile is:

- payload: 1,637 files;
- payload bytes: 212,457,413 bytes;
- payload size: approximately 202.6 MiB;
- increase over the 125.1 MiB headless profile: approximately 77.5 MiB.

The graphics validation launches `octave.exe --no-gui`, selects the Qt toolkit,
creates a visible figure and plot, creates and updates a waitbar with a
`createcancelbtn` callback, verifies both graphics handles, then closes them and
exits normally. The isolated builder validation reports:

`QT_GRAPHICS_WAITBAR_PROBE=pass`

The standard numerical and MEX validation suite also passes on the same
graphics-enabled artifact with the full Octave installation excluded from
`PATH`.

Consumers using this profile should launch through `octave.exe --no-gui`
when Qt plotting/waitbars are required. The default headless runtime continues
to use `octave-cli.exe --no-window-system` and does not carry the Qt overhead.

Plot-file export through `print` is not yet part of the graphics-profile
acceptance test; add an explicit export test and any required image codec support
if exported PNG/PDF/SVG files are part of a consumer workflow.

## Validation results

The generated runtime passed:

- `test/test_smoke.m`;
- `testModelsAndExamples:test_ex_poisson1`;
- all `testSolvPoisson1` cases;
- all `testAssemblea` cases, including 1-D/2-D/3-D mass, diffusion, and
  convection assembly;
- `testSolver:test_solvetime_BE_diffusion2`;
- `testSolver:test_solvestat_newton_partial_solcomp`;
- a separately compiled MEX probe loaded by the generated runtime, with
  `MEX_RUNTIME_PROBE=pass`.

With `-GraphicsSupport`, the same runtime also passes both the low-level Qt
figure/plot/waitbar probe and the standard numerical/MEX validation suite.

The selected eigenvalue reference check
`testSolver:test_solveeig_default_imass` was also investigated. It misses its
`1e-10` reference tolerance under both the full GNU Octave 11.3.0 installation
and the reduced runtime, so it is not evidence of a pruning regression.

## Size floor and further reduction

The current hosted stock-distribution headless payload is approximately 90 MiB.
Its PE import graph reaches every DLL staged in the 54-file native `bin` closure,
so ordinary deletion of another stock DLL would prevent `octave-cli.exe` from
loading. Further material native reductions require rebuilding Octave with
optional dependencies disabled rather than additional binary pruning.

The repository now carries an experimental pinned Windows source-build lane in
`.github/workflows/build-windows-source-runtime.yml`. Its baseline disables Qt,
FLTK, OpenGL, GraphicsMagick, FreeType/fontconfig, readline, Java, documentation,
and the unsupported native families already omitted by the stock headless
payload. It then measures two incremental changes independently: a
FILE/HTTP/HTTPS-only curl 8.23.0 build using Windows Schannel, followed by an
explicit `schannel-fftpack-probe` using `--without-fftw3 --without-fftw3f` to
request Octave's documented FFTPACK fallback. The exact pinned 11.3.0 source
archive contains no bundled `liboctave/external/fftpack` implementation, while
`dNDArray.cc` and `CNDArray.cc` guard the public FFT methods with `HAVE_FFTW`
and throw when FFTW is disabled. The probe therefore records the requested
FFTPACK backend and the unavailable public FFT contract as a rejected A/B result
under a distinct profile. The lane records payload/archive sizes, the complete
PE dependency graph, and
source/build provenance for all three variants; one comparison job measures
startup on the same hosted runner, benchmarks FFT on the two compatible FFTW
artifacts, and verifies the documented FFTPACK fallback is unavailable in the
pinned build. Only the FFTW archives enter the source-independent minimal
qualification suite. That suite runs the generic runtime contract and packaged
MEX loader probe through `setup-windows`, then records the exact runtime-manifest
and runner-archive hashes together with comparison and reproducibility evidence.
The source-built candidates are explicitly no-help profiles: runtime assembly
removes `doc-cache` and `built-in-docstrings`, retaining the stock distribution
profile as the help-enabled default while carrying the already-qualified ~2.8 MiB
content reduction into the source-build measurements.
An opt-in reproducibility mode rebuilds each source variant from a fresh work
root and requires the complete runtime-manifest hash to match before the variant
can be considered for promotion.

Hosted run `49259710287` satisfied those gates for both FFTW candidates. The
selected source variant is `schannel-fftw`: 79,258,321 payload bytes,
26,234,804 gzip bytes, and 19,737,335 zstd bytes versus 87,449,399,
29,862,008, and 22,567,967 for `stockcurl-fftw`. On the same hosted runner,
median startup measured 120.813 ms versus 125.968 ms and the 20 x 2^18 FFT
benchmark measured 0.049977064 s versus 0.053222179 s. The Schannel build also
uses a 32-file native `bin` closure instead of 43. Promotion is restricted to GNU
Octave 11.3.0 Windows headless and is locked by
`util/windows-source-promotion.json`; Windows Qt and other Octave versions retain
the stock-distribution path.

The promoted source-built headless payload is 79,258,321 bytes (about 75.6 MiB),
with a 26,234,804-byte gzip archive and a 19,737,335-byte zstd runner archive.
The optional Qt profile remains a separate stock-distribution runtime artifact.

## Distribution packaging

Release artifacts are runtime-only archives under the
`octave-minimal-runtime-*` namespace. Platform setup actions install those
archives directly into the caller's job and expose `octave`/`octave-cli` without
requiring a system GNU Octave installation. Runtime trees stay relocatable and
carry the applicable redistribution notices and source/build provenance required
by the release publisher.

## Remaining work

The remaining work is repository release validation: bind the promoted Windows
source artifact to the lock, run the all-platform build-only release rehearsal,
publish the next downstream revision from `main`, and run the public setup smoke
workflows against that release. There is no downstream application packaging
phase in this repository.

## Acceptance criteria

The stripped Octave runtime is acceptable when:

- the stock Qt runtime is reproducibly generated by `util/build_octave_runtime.ps1`
  from the supported GNU Octave Windows distribution;
- the promoted 11.3.0 headless runtime is reproducibly built from the pinned GNU
  Octave source using the pinned official Windows distribution as its
  MinGW/MSYS2 toolchain/dependency sysroot, with source/toolchain/curl hashes and
  the source modification/build scripts recorded in promotion evidence;
- the release selector accepts only the exact promoted 11.3.0 manifest/archive
  hashes after comparison, repeat-build reproducibility, and the minimal
  qualification suite all match that artifact, and falls back to stock headless
  for other versions;
- the source-independent minimal runtime contract passes through the installed
  runner shim with ambient Octave excluded, including representative sparse
  stationary/transient/nonlinear/eigen behavior, persistence, process handling,
  and runner cleanup/isolation;
- the packaged qualification MEX loader/API probe passes in that same generated
  runtime;
- published runtime archives use only generic `octave-minimal-runtime-*`
  identifiers and install without a system Octave installation or permanent
  `PATH` edits;
- setup actions pass the source-independent contract against the public release
  on supported Windows, Linux, and macOS runners;
- redistribution includes the required GNU Octave license and corresponding
  source compliance material.

The current source checkpoint is the selected 75.6 MiB Schannel/FFTW headless
payload (18.8 MiB zstd runner archive) plus the existing stock Qt payload. The
source-independent minimal runtime suite and packaged MEX probe are the hosted
source-promotion gate, and release selection/publisher validation bind the
11.3.0 headless artifact to immutable source/toolchain/curl and qualification
evidence. The repository's release contract ends at the standalone GNU Octave
runtime and its setup actions.
