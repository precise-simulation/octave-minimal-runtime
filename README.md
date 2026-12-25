# Minimal GNU Octave runtime

This repository builds standalone minimal GNU Octave runtimes. The qualified Windows runtime is derived from
the official GNU Octave 11.3.0 Windows x64 distribution. The Linux runtime is
built from the pinned GNU Octave 11.3.0 source release and is being qualified as
a relocatable x86-64/glibc artifact. Both paths remove compiler, development,
documentation, and GUI content that is not needed by their runtime profile.

The Windows build produces two profiles:

- `headless-cli-minimal`: 1,192 files and 94,434,682 payload bytes
  (about 90.0 MiB), launched with
  `mingw64\bin\octave-cli.exe --no-window-system`;
- `qt-graphics`: 1,609 files and 177,278,605 payload bytes
  (about 169.1 MiB), adding the Qt runtime and plugins needed for native
  Octave figures and waitbars.

Current Windows builds carry one small deterministic qualification MEX used only
to verify loader behavior through the runner shim.
The Windows builder stages both profiles from the official distribution.
The headless profile drops Octave's bundled tests, fonts, translations,
`CITATION`, and `NEWS`, while retaining the `doc-cache` and
`built-in-docstrings` databases used by `help` and `lookfor`. The Qt profile
retains those graphics and localization assets.
Both Windows profiles also remove ten upstream `.oct` modules whose required
Qhull, FLTK, GLPK, SUNDIALS, PortAudio, libsndfile, or gnuplot runtime
components are not packaged. The builder refuses that pruning if one of those
prerequisite families is later added, including version-renamed DLLs, so newly
supported functionality is not silently discarded. This pruning is qualified
only for Octave 11.3.0; other versions retain their `.oct` modules until the
dependency contract is reviewed. `fftw.oct` and `gzip.oct` remain packaged and
are exercised under the isolated runtime `PATH` in CI.
The Linux and macOS workflows build both profiles from source. The Qt profile
adds native Octave figures and waitbars. On Linux and macOS, use
`bin/octave-runtime-qt` to launch with graphics or `bin/octave-runtime` for
headless execution.

The detailed qualification history, packaging contract, and remaining runtime
integration work are recorded in
[`plans/in-progress/stripped-octave-runtime.md`](plans/in-progress/stripped-octave-runtime.md).

## GitHub Actions

`.github/workflows/build-windows-runtime.yml` is the canonical build and runs
on `windows-2025`. It:

1. downloads the official `octave-11.3.0-w64.7z` distribution;
2. verifies SHA-256
   `fd3cf0e885467a15211b8ceded42800432a5462481324d49a896ef257e05d1a0`;
3. runs the distribution `post-install.bat` with an isolated Windows system
   `PATH`;
4. builds and verifies the headless runtime;
5. runs the headless numerical probe with only the generated runtime and Windows
   system directories on `PATH`;
6. builds the Qt graphics payload and verifies its manifest/components;
7. repeats both builds and compares their manifest hashes;
8. extracts each `.tar.gz` archive and verifies the complete payload
   against the embedded manifest;
9. recompresses the exact headless tar payload as a zstd level 19 runner archive,
   verifies it after extraction, and tests it through `setup-windows`;
10. publishes `.tar.gz` archives, the headless runner `.tar.zst`, and SHA-256
    files as workflow artifacts.

Hosted run `45770870709` passed the Windows checks with the earlier `.7z`
packaging twice on independent `windows-2025` runners at commit `6cad911`.
Both attempts produced the same manifest SHA-256 values:
`874FC57B890A537300CBB05B323B73E4B71A73C39620170B2FB40424E33ABEDB`
for headless and
`8018D391679965EA07EBB8569A379652685DCCAD1B5E3608D62D312FB4719570`
for Qt. The builder removes Octave's generated bundled-package registry because
its only cross-run difference is a wall-clock timestamp and all referenced
bundled packages are already pruned from the runtime.

### Experimental Windows source-build lane

`.github/workflows/build-windows-source-runtime.yml` is the size-optimization
lane below the stock-distribution pruning floor. It builds the pinned GNU Octave
11.3.0 source archive (SHA-256
`2b80f3149b2de6d1f4f2fcb4fe6515a17eb363b52111bf57b90f37bf6f5e12e1`)
with the separately pinned official Windows 11.3.0 distribution used as the
MinGW/MSYS2 compiler and dependency sysroot. The source
build disables Qt, FLTK, OpenGL, GraphicsMagick, FreeType/fontconfig, readline,
Java, documentation, and the native optional families already absent from the
qualified stock headless runtime. Runtime assembly rejects any resulting Qt,
FLTK, GraphicsMagick, fontconfig, FreeType, GL2PS, readline, or native OpenGL
dependency so the measured artifacts prove the cut at the PE-closure level.

The workflow builds three independent headless variants so each optimization is
measured against the previous step:

- `stockcurl-fftw`: source-built headless Octave using the pinned sysroot curl
  and FFTW libraries;
- `schannel-fftw`: replaces that curl/TLS closure with curl 8.23.0 from
  `util/manylinux-deps.lock`, built as a shared FILE/HTTP/HTTPS-only library
  using Windows Schannel;
- `schannel-fftpack-probe`: requests Octave's documented bundled FFTPACK
  fallback with `--without-fftw3 --without-fftw3f`. The exact pinned 11.3.0
  source archive contains no `liboctave/external/fftpack` implementation and
  guards the public `fft`/`ifft` array methods with `HAVE_FFTW`, so the runner
  must observe Octave's explicit FFTW-unavailable error. This artifact records
  `fft_requested_backend=fftpack` and the unavailable public FFT contract under
  the separate `headless-cli-minimal-nohelp-fftpack-probe` profile and is not a
  compatible promoted runtime candidate.

Every variant records its source/toolchain hashes, configure arguments, complete
PE dependency graph, file hashes, payload size, and archive sizes. After all
three builds complete, one comparison job measures the three artifacts
sequentially on the same Windows runner. It records startup timing for all
variants, runs the identical FFT workload for the two FFTW builds, and verifies
the documented FFTPACK fallback is unavailable in the pinned 11.3.0 build. The
two compatible FFTW archives are then verified through `setup-windows` and run
the source-independent minimal qualification suite in
`test/octave_runtime_contract.m`, including the packaged MEX loader probe. The
workflow records qualification evidence keyed by the exact runtime-manifest and
runner-archive SHA-256 values and, when repeat-build verification is requested,
binds that evidence to the matching reproducibility and comparison records.
The compatible source-built candidates use the distinct
`headless-cli-minimal-nohelp` profile: assembly removes `doc-cache` and
`built-in-docstrings`, preserving the stock help-enabled profile as the default
while including the previously qualified ~2.8 MiB no-help reduction in this
production-size experiment.
Manual and reusable-workflow callers can also enable `verify_reproducibility`.
Each matrix variant is then rebuilt from a fresh work root in a separate runner
job, and its complete runtime manifest must be byte-identical to the first build.
Keeping the repeat build in a separate job gives both source compilations their
own GitHub Actions execution budget.

Hosted run `49259710287` completed that gate for both FFTW candidates. The
production selection for GNU Octave 11.3.0 Windows headless is
`schannel-fftw`: 79,258,321 payload bytes, 26,234,804 gzip bytes, and
19,737,335 zstd bytes versus 87,449,399, 29,862,008, and 22,567,967 for
`stockcurl-fftw`. On the same hosted runner, median startup measured 120.813 ms
versus 125.968 ms and the 20 x 2^18 FFT benchmark measured 0.049977064 s versus
0.053222179 s; Schannel also reduced the native `bin` closure from 43 files to
32.

`util/windows-source-promotion.json` locks the promoted manifest and archive
hashes plus source/toolchain/curl provenance. The release workflow uses the
source-built Schannel/FFTW runtime only for Windows x64 headless GNU Octave
11.3.0 and only after fresh repeat-build and minimal-suite evidence validates
against that lock. Windows Qt continues to use the official GNU Octave Windows
distribution, and versions other than 11.3.0 keep the stock Windows headless
path until independently qualified and added to the promotion contract.

## GitHub Releases

Maintainer release and recovery procedures are in [`RELEASING.md`](RELEASING.md).
The active workflows and publisher validation define the current release
contract; completed plans document historical qualification work and may describe
older release baselines.

### Release latest GNU Octave

Use **Actions > Release latest GNU Octave > Run workflow** on the repository's
default branch. The default mode detects the latest stable version on the GNU
Octave download page and publishes it only when it is newer than the highest
published downstream release tagged `v<version>-<revision>`. The workflow derives
the next tag as `v<version>-1`. Manual publishing is restricted to the default
branch.

Select **Build only** to build and qualify that latest stable version without
creating a tag or release. Its runtime packages and build evidence remain
available as Actions artifacts. The standalone platform workflows still default
to the pinned GNU Octave 11.3.0 URLs and SHA-256 values documented below.

Before building, the resolver downloads the official source tarball and Windows
x64 archive with their detached signatures. It imports the official GNU
OpenPGP keyring, accepts only signers listed in
[`util/octave-release-signers.txt`](util/octave-release-signers.txt), computes
SHA-256 digests, and passes the verified URLs and digests to each platform
build. Each platform verifies the exact archive bytes it consumes. If an
expected upstream archive or signature has not appeared yet, the run ends with
a summary and starts no builds; network, parsing, and signature errors fail the
run.

Pushing a tag such as `v11.3.0-4` or `v11.3.0-rc1` runs a version-specific
rebuild or prerelease. The tag's upstream version selects the Octave inputs, and
the platform packaging and runtime checks require that same version. Publishing
is serialized across manual and tag runs. After every package and checksum
passes, a manual release gets an annotated tag at the build commit. The publisher
creates or resumes a matching draft, uploads only missing assets, rejects
same-name assets with different bytes, verifies the complete asset set, attaches
`release-metadata.json`, and publishes the draft. A rerun can resume an
interrupted upload from the original run's artifacts.
Archive names use `octave-minimal-runtime-<platform>-<arch>-<profile>.tar.gz`.
Every archive has a matching SHA-256 file.

The release workflow also publishes runner-oriented zstd archives for every
headless profile. Each contains the same runtime tree as its `.tar.gz`, compressed
with zstd level 19 to favor repeated downloads while retaining fast decompression.

On Windows, use `setup-windows` to download, verify, extract, and expose the
runtime as `octave`/`octave-cli` while preserving the job's existing `PATH` and
`OCTAVE_PATH`:

```yaml
- uses: precise-simulation/octave-minimal-runtime/setup-windows@main
- run: octave --quiet --eval "disp(OCTAVE_VERSION)"
```

On Linux, use `setup-linux` for the equivalent setup:

```yaml
- uses: precise-simulation/octave-minimal-runtime/setup-linux@main
- run: octave --quiet --eval "disp(OCTAVE_VERSION)"
```

On macOS, `setup-macos` selects the Apple Silicon or Intel runtime from the
runner architecture:

```yaml
- uses: precise-simulation/octave-minimal-runtime/setup-macos@main
- run: octave --quiet --eval "disp(OCTAVE_VERSION)"
```

Pin the action ref in production CI. For byte-level runtime pinning, also pass
`expected-sha256` with the checksum for the selected release archive; the action
still verifies the published `.sha256` sidecar when no explicit pin is supplied.
`download-base-url` can point at an HTTPS mirror; `file://` URLs are also
accepted for qualification workflows.
The Windows action supports Windows x64 runners. The Linux action supports Linux
x64 runners with glibc 2.35 or newer; `ubuntu-24.04` is the currently qualified
GitHub-hosted runner target. The macOS action supports macOS 15 or newer on
`arm64` and `x86_64`; the qualified hosted targets are `macos-15` and
`macos-15-intel`.

The platform build workflows execute `test/octave_runtime_contract.m` against
freshly built runner archives. The manual post-release runner setup workflows
execute the same contract against the public `latest` release through the
installed `octave-cli` shim. This self-contained compatibility suite does not
use product source; it exercises the sparse assembly/solver, generalized eigen,
transient and nonlinear solve, MAT-v7 persistence, JSON/file publication,
temporary path/environment/diary handling, external-process, and shim-isolation
behaviors required by the runtime contract.
Freshly built runner archives must also load a packaged qualification MEX
through the installed shim; this keeps the MEX-loader check independent of
product source and downstream compiler availability. Runner contract jobs
invoke Octave from an unrelated temporary working directory so the setup path
cannot rely on the repository or runtime installation being the current
directory.

The `headless` and `qt` suffixes are available for Windows x64, Linux x64,
macOS Apple Silicon (`arm64`), and macOS Intel (`x64`).

For the standard `.tar.gz` packages, use `tar -xzf` followed by the downloaded
archive filename. The platform setup actions handle the runner archives directly.

Linux and macOS also publish each runtime manifest as a separate file. Windows
publishes `windows-headless-selection.json`, which records whether the headless
archive came from the stock or source path and, for the promoted source runtime,
the exact qualification/reproducibility evidence and source/toolchain/curl
provenance. The same receipt is embedded in `release-metadata.json` with the
verified upstream inputs. The promoted 11.3.0 release also publishes the four
source-build/comparison/reproducibility/minimal-qualification evidence JSON files
and the pinned `curl-8.23.0-COPYING` notice alongside the runtime assets.

## Linux source builds

`.github/workflows/build-linux-runtime.yml` is the first Linux x86-64 hosted
checkpoint. It runs on `ubuntu-24.04` inside a digest-pinned Ubuntu 22.04
container and builds GNU Octave 11.3.0 from the pinned source archive with
SHA-256
`2b80f3149b2de6d1f4f2fcb4fe6515a17eb363b52111bf57b90f37bf6f5e12e1`.
The Ubuntu package repositories remain mutable; each run records the exact
resolved `dpkg` package versions in the manifest and uploaded build evidence.
Both Linux profiles target glibc 2.35, the baseline in Ubuntu 22.04.
The Qt profile bundles Qt 5 and its XCB platform plugin. Graphics use an
X11-compatible display, the host OpenGL implementation, and the host
`libstdc++.so.6` so graphics drivers can load their own dependencies.

`util/build_octave_runtime_linux.sh` configures a shared-library Octave build
with BLAS/LAPACK, SuiteSparse, ARPACK, FFTW, HDF5, Qhull, libcurl, and MEX
support while disabling Java, documentation, FLTK, and ImageMagick integration.
The numerical stack continues to use the declared Ubuntu build dependencies.
libcurl instead comes from a pinned auxiliary prefix built by
`util/build_manylinux_deps.sh --profile curl`: zlib 1.3.2, OpenSSL 3.0.22,
and curl 8.23.0 from `util/manylinux-deps.lock`. That curl build retains
HTTPS, zlib, and `file://` support while disabling PSL, SSH, HTTP/2, IDN,
Brotli, zstd, LDAP, mail protocols, and other unused protocol backends. The
headless profile also disables Qt and OpenGL. The builder installs into
the configured private prefix inside the disposable build container, copies out
the runtime tree, removes development-only payload, and creates a
relative launcher that
sets the packaged Octave home, supplies a deterministic child `PATH`, and
disables Octave startup files without requiring a system Octave installation.

`util/linux_runtime_tool.py` derives the packaged ELF closure from `DT_NEEDED`
entries. Non-glibc dependencies are copied into `lib/runtime-deps`; Octave-owned
libraries are exposed there through relative symlinks. Every packaged ELF object
receives an `$ORIGIN`-relative search path and is stripped with
`strip --strip-unneeded` before the post-build audits and manifest are written.
Verification rejects unresolved
dependencies, non-relative RPATH/RUNPATH entries, external symlink targets,
non-x86-64 ELF objects, source/build paths in loader-visible ELF metadata, and
source/build paths in every other delivered file. The only raw-byte exception is
an enumerated set of 30 GNU Fortran diagnostic source filenames embedded in GNU
Octave 11.3's `liboctave.so.13.0.2`; any other source-prefix occurrence and every
build-prefix occurrence still fail the audit.

The Linux manifest records file types, modes, regular-file sizes/SHA-256 values,
symlink targets, build/compiler provenance, exact resolved `dpkg` package
versions, the host-library allowlist, and the maximum required `GLIBC`,
`GLIBCXX`, `CXXABI`, and `GCC` symbol versions. The release workflow checks
that both Linux profiles use the same build baseline and that neither exceeds
the glibc 2.35 symbol ceiling. It also requires libcurl, OpenSSL, and zlib to
resolve from the pinned auxiliary prefix and rejects optional libcurl dependency
families that the minimal build is configured to exclude.

The workflow validates sparse linear algebra, ARPACK, FFTW, HDF5, Qhull
geometry, libcurl URL I/O, JSON support, and an externally compiled MEX probe
under a minimal environment. It then emits a metadata-preserving `.tar.gz` and,
for headless, an equivalent zstd-compressed runner archive. It extracts the
archives to a different absolute path and reruns manifest, ELF, dependency, and
relocation smoke checks on the extracted tree. Compatibility jobs use the runner
archive for headless and test in clean Ubuntu 22.04 and 24.04 containers. The Qt
jobs also open a plot and a waitbar under Xvfb.

The compatibility jobs also trace the numerical, MEX, host-CA, and HTTPS probes
with `strace` from a controlled working directory and `TMPDIR`. A host-side audit
considers only successful opens and executions after the packaged `octave-cli`
starts. Executions must stay inside the runtime. Host libraries are limited to
the documented glibc/NSS surface under `/lib`, `/lib64`, `/usr/lib`, or
`/usr/lib64`; the Qt profile additionally permits the host `libstdc++.so.6`
needed by its graphics stack. Runtime data may use the resolver/NSS and user
identity configuration, timezone and TLS-library configuration, supported CA
bundles, `/dev/null`, `/dev/random`, `/dev/urandom`, and kernel information
under `/proc` and `/sys`. Other successful file access must remain inside the
runtime tree, qualification work directory, or workflow-provided test CA. The
job also verifies that the manifest embedded in the extracted archive exactly
matches the standalone manifest artifact before qualification begins.

Hosted run `45781365018` passed the Linux qualification path at commit `95bbb4d`.
The qualified headless payload contains 1,182 files and 102,752,311 bytes
(about 98.0 MiB). The release workflow publishes both the standard `.tar.gz` and
the runner-oriented `.tar.zst`; release checksums define their exact bytes.
The runtime closure contains 61 bundled non-host dependency SONAMEs and the
manifest records 259 installed `dpkg` package/version entries. Maximum required
symbol versions are `GLIBC_2.35`, `GLIBCXX_3.4.30`, `CXXABI_1.3.9`, and
`GCC_4.3.0`.

## macOS Apple Silicon source builds

`.github/workflows/build-macos-runtime.yml` builds GNU Octave 11.3.0 from the
same pinned source release on the standard GitHub-hosted `macos-15` Apple
Silicon runner. Both profiles target arm64 macOS 15. The headless profile disables
Qt and OpenGL. The Qt profile bundles Qt 6 and the Cocoa platform plugin.
The Octave headers plus `mkoctfile` and
`octave-config` are retained so downstream MEX modules can be compiled against
the packaged runtime.

`util/build_octave_runtime_macos.sh` uses Apple Clang for C/C++ and Homebrew
GFortran for Fortran, with Homebrew numerical/runtime dependencies except for
ARPACK-NG 3.9.1, which is built from `util/manylinux-deps.lock` with MPI
disabled against Homebrew OpenBLAS. It builds a
qualification MEX before pruning, then calls `util/macos_runtime_tool.py` to
derive the recursive Mach-O closure. Non-system dylibs are copied into
`lib/runtime-deps`; non-system load commands and dylib install IDs are rewritten
to direct `@loader_path` references so the shipped runtime does not depend on
Homebrew or `DYLD_*` environment variables.

The delivered `mkoctfile` entry point is a relocatable wrapper around Octave's
versioned tool. It derives `OCTAVE_HOME` from its own location, defaults C/C++
compilation to `/usr/bin/clang` and `/usr/bin/clang++`, and removes the Homebrew
include/library defaults captured during the source build. A Fortran compiler is
not bundled; callers that need Fortran MEX compilation must provide one explicitly.
`octave-config` is wrapped the same way so its include and library paths follow
the extracted runtime instead of the configured build prefix.

Verification requires arm64-only Mach-O files, internal symlinks and dependency
resolution, no external Homebrew loader metadata, and a declared macOS deployment
floor that is at least as new as every delivered Mach-O `LC_BUILD_VERSION`.
After loader-path rewriting and configured-prefix sanitization, local Mach-O
symbols are removed with `strip -x`; all mutation finishes before ad-hoc code
signing. The runtime is then
tested from an isolated environment with sparse linear algebra, ARPACK, FFTW,
HDF5, Qhull geometry, JSON, and both MEX and `.oct` modules compiled by the
packaged `mkoctfile`.
The deterministic `octave-minimal-runtime-macos-arm64-headless.tar.gz` archive is
extracted to a different absolute path and verified again. Hosted qualification
also removes `/opt/homebrew` from the filesystem while rerunning the numerical
and packaged-MEX probes. The Qt profile also opens a plot and a waitbar with
Homebrew unavailable.
The headless build also emits the equivalent zstd runner archive and qualifies it
through `setup-macos` on a fresh `macos-15` job.
Manual or reusable workflow calls can set `compare_run_id` to a prior successful
run of the same commit; a separate determinism job then requires the archive and
manifest bytes to match exactly.

Hosted probe run `46221864133` proved the source build and numerical/MEX path
on `macos-15`. It produced a native arm64 `octave-cli`, an installed tree of
about 67 MiB before production pruning/closure staging, and identified the
Homebrew/GFortran dylibs that must be bundled. The production workflow adds
recursive Mach-O relocation, minimum-macOS auditing, ad-hoc signing, archive
relocation tests, and build/toolchain provenance to that source-build result.

`.github/workflows/release-runtime.yml` builds and verifies the macOS arm64
artifact alongside the Windows and Linux runtimes and publishes its archive,
checksum, and manifest. The current standalone macOS artifact is ad-hoc signed;
a Gatekeeper/notarization distribution can replace that signing stage with
Developer ID signing and notarization after the MEX library-validation policy is
qualified. If a release tag already exists, publication compares same-named
assets byte-for-byte and refuses to replace an existing asset with different
content.

## macOS Intel source builds

`.github/workflows/build-macos-intel-runtime.yml` builds the same pinned GNU
Octave 11.3.0 source on the `macos-15-intel` runner, targeting x86_64 macOS 15.
It shares `util/build_octave_runtime_macos.sh` and
`util/macos_runtime_tool.py` with the Apple Silicon lane; both select the
architecture from `MACOS_RUNTIME_ARCHITECTURE` (defaulting to `uname -m`) and
apply the same profile selection, Mach-O relocation, ad-hoc signing,
deployment-floor audit, archive determinism check, and numerical/MEX
qualification.

The Intel lane builds the pinned OpenBLAS 0.3.34 source from
`util/manylinux-deps.lock` instead of packaging the full Homebrew x86_64
OpenBLAS dylib. `util/build_openblas_macos.sh` keeps the complete LP64
BLAS/LAPACK/CBLAS/LAPACKE interface and pthread runtime, but limits dynamic CPU
kernels to the OpenBLAS Prescott fallback plus Haswell and Skylake-X. The build
uses `TARGET=PRESCOTT` so OpenBLAS retains the x86_64 extended-precision export
surface present in the Homebrew bottle while still omitting the unused CPU
kernel families. Octave and
the private serial ARPACK build are both linked against this private prefix.
The runtime manifest records the source hash, build options, effective dynamic
core list, toolchain, and resulting dylib hash/size. Homebrew OpenBLAS remains
installed on the Intel build host for dependency stability but is excluded from
runtime build provenance when the private OpenBLAS prefix is selected. The Apple
Silicon lane continues to use Homebrew OpenBLAS.

Because Homebrew stopped producing new Intel bottles in September 2026, the
Intel workflow disables Homebrew API/auto-update behavior and pins
`homebrew/core` to the qualified August 24, 2026 snapshot
`a18de1aa60a07cc0b90be90c00ffffa6a7a787bb`. Dependency installation uses
`--force-bottle`; if that snapshot can no longer provide an x86_64 bottle, CI
fails immediately instead of spending the two-hour runner budget compiling
large dependencies such as GCC or Qt from source.

Intel Homebrew lives at `/usr/local`, whose parent entry is on the read-only
system volume, so the host-isolation probe hides the contents of `/usr/local`
and restores them afterwards instead of renaming the directory. Compact
OpenBLAS hosted run `48754952986` passed the headless lane with 1,947 files,
88,399,179 payload bytes (about 84.3 MiB), a 27,544,314-byte `.tar.gz`, and a
20,076,100-byte runner `.tar.zst`. Run `48764006571` passed the Qt lane with
1,994 files, 174,252,983 payload bytes (about 166.2 MiB), and a 62,264,445-byte
`.tar.gz`. The artifacts support Intel Macs on macOS 15 and later.
The headless workflow publishes a zstd runner archive and qualifies it through
`setup-macos` on `macos-15-intel`.
Manual runs can also set `performance_compare_run_id` to a prior successful
Intel runtime run. A same-host compatibility job then requires the compact and
comparison OpenBLAS dylibs to expose the same defined global symbol table and
runs alternating process-level dense real/complex BLAS and LAPACK samples at
one and four threads. The job rejects a greater than 25% median slowdown as a
coarse acceptance budget rather than a statistical confidence threshold.
Artifact-only validation run `48967507231` compared compact run `48960296349`
against Homebrew baseline `48721594662` on the same Intel runner. All 5,141
defined global OpenBLAS symbols matched. Median compact/Homebrew runtime ratios
were 0.3970 at one thread (0.459321022 s versus 1.157063007 s) and 0.2815 at
four threads (0.265118003 s versus 0.941941023 s), comfortably inside the
acceptance budget. Supplying both `compare_run_id` and
`performance_compare_run_id` selects artifact-only comparison mode and skips
the expensive build matrix.

## Minimal Windows qualification suite

Windows runtime promotion is standalone and does not fetch or require any
application checkout, private qualification bundle, or packaged Python runtime.
The hosted build installs the exact runner archive through `setup-windows` and executes
`test/octave_runtime_contract.m` from a hostile working directory with hostile
Octave init-file overrides. The suite exercises the Octave behaviors needed by
the stripped runtime: sparse stationary and transient solves, generalized
eigenproblems, nonlinear Newton solves, model persistence, runner state/error
cleanup, external-process behavior, and the packaged MEX loader probe.

The source-build workflow emits a minimal-qualification evidence artifact for
each FFTW candidate. That evidence records the selected variant, Octave version,
source-build profile, curl and FFT modes, runtime-manifest SHA-256, installed
runner-archive SHA-256, and hashes of the source-build/comparison evidence. When
`verify_reproducibility=true`, it also requires and records matching
repeat-build evidence before setting `promotion_eligible=true`. Comparison
evidence carries the exact manifest, gzip, and zstd hashes that were benchmarked,
so performance data cannot be attached to a different artifact by variant name
alone.

## Builder interface

`util/build_octave_runtime.ps1` implements the hosted stock-distribution
runtime builder. It accepts GNU Octave inputs and runtime profile options only;
it has no application-source, private-bundle, or packaged-Python integration
path.

The generated tree can be checked independently with
`util/verify_octave_runtime.ps1`. Pass `-ArchivePath` to test and extract a
`.tar.gz` archive or an older `.7z` archive and verify that its complete file
set, sizes, and SHA-256 hashes match the manifest.

Visible Qt graphics qualification requires an interactive Windows runner. The
standard GitHub-hosted build verifies the Qt payload and components without
opening visible windows. The Windows Qt package uses an explicit plugin allowlist:
the native Windows platform plugin, modern Windows style, SVG icon engine, and
GIF/ICO/JPEG/SVG image plugins. Alternate QPA backends and supplemental ICNS,
JP2, MNG, TGA, TIFF, WBMP, and WebP Qt image plugins are omitted. Jasper, MNG,
TIFF, and WebP support DLLs are also omitted once the retained PE closure no
longer imports them; JPEG and zstd remain because retained Qt libraries use them
directly. The standalone runtime does not package GraphicsMagick
configuration/delegate files or Ghostscript, so those image/export paths are not
part of its qualified contract.
Hosted run `48793306628` measured the final Qt payload at 177,265,805 bytes
and the deterministic `.tar.gz` at 65,130,749 bytes, reductions of 3,533,070
raw bytes and 1,486,247 compressed bytes from the qualified `f7d4775`
baseline.

## Scope boundary

This repository builds and publishes standalone GNU Octave runtime artifacts.
Application source code, application-specific Python runtimes, proprietary
helpers, and product installers are not inputs to this build and are not
included in its release artifacts.

## Experimental browser WebAssembly investigation

The repository contains an experimental WASM feature profile, a pinned
patched-Flang build script, and dedicated CI qualification workflows. It does
**not** yet build or publish an Octave WASM runtime. The Flang compiler/runtime
and its INTEGER(8), descriptor, and I/O ABI are covered by a dedicated smoke
suite. A separate wasm32 lane now builds Netlib reference BLAS/LAPACK with
32-bit integers and tests Fortran `CHARACTER` hidden lengths, then builds static
PCRE2, zlib, SuiteSparse, and RapidJSON against that toolchain. These are
qualification candidates until the hosted build and numerical smoke tests pass.
The native Linux build's GFortran and ELF assumptions cannot be reused as-is.

See [the WASM investigation plan](plans/in-progress/wasm-runtime.md),
[the feature profile](profiles/wasm-core.json),
[the pinned Flang build script](util/build_flang_wasm.sh), and the
[Flang build workflow](.github/workflows/build-flang-wasm.yml). The dedicated
[wasm32 BLAS/LAPACK qualification workflow](.github/workflows/wasm32-blas-lapack.yml)
builds the pinned Netlib reference libraries, tests 32-bit integer and Fortran
`CHARACTER` hidden-length calling conventions, and compiles/smoke-tests the
remaining required core dependencies before Octave configure.
