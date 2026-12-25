# Experimental browser WASM runtime

## Status

The `feature/wasm-core` branch begins an additive investigation. This is not yet a working Octave WebAssembly build. It pins GNU Octave 11.3.0 source archive SHA-256 `2b80f3149b2de6d1f4f2fcb4fe6515a17eb363b52111bf57b90f37bf6f5e12e1`, matching the existing native build. The profile and qualification contract are defined; the full cross-compilation lane is gated on a validated numerical dependency toolchain.

## Objective

Build a small GNU Octave core that starts in a browser worker. Optional capabilities and large assets should be fetched only when requested. The intended API is asynchronous: initialize once, await readiness, then evaluate code without blocking the UI thread.

## Why the native builder is not directly portable

The native Linux builder requires GCC, G++, and GFortran and assembles a relocatable ELF dependency closure. Emscripten supplies C/C++ compilation and WebAssembly linking, but not a drop-in Fortran compiler or native ELF runtime. Octave itself contains Fortran source and requires BLAS/LAPACK; FFTW is strongly recommended for FFT performance. A working candidate exists: r-wasm's patched LLVM Flang emits wasm32 objects and supplies a Fortran runtime library. Its LLVM source must be pinned (the upstream flake currently records commit `c2d615152b29ddd6efab74ed8be773078d3f9595`) and built with the matching Emscripten toolchain. Reusing native libraries or simply changing `CC` to `emcc` is invalid.

## Build gates

1. **Toolchain:** use the patched LLVM Flang route maintained by [r-wasm/flang-wasm](https://github.com/r-wasm/flang-wasm). Its Nix recipe pins LLVM source at `c2d615152b29ddd6efab74ed8be773078d3f9595`; the branch now contains a pinned build script and CI lane. The ABI gate also needs runtime qualification: upstream flang-wasm issue [#12](https://github.com/r-wasm/flang-wasm/issues/12) documents unresolved wasm32/i64 signature mismatches in Fortran I/O and intrinsic runtime calls. Issue [#9](https://github.com/r-wasm/flang-wasm/issues/9) documents a wasm32 descriptor-width bug and a runtime-side fix. Our smoke test now exercises SUM, POINTER/ALLOCATABLE descriptors, INTEGER(8) output, and INQUIRE. Do not proceed to Octave configure until this passes.
2. **Numerics and core libraries:** build and test target BLAS, LAPACK, PCRE2, zlib, SuiteSparse, and RapidJSON. The new `.github/workflows/wasm32-blas-lapack.yml` lane builds pinned Netlib reference BLAS/LAPACK 3.12.1 with the patched Flang toolchain as the correctness baseline. Its C and Fortran probes assert 32-bit default/C integers, 32-bit `size_t` CHARACTER hidden lengths, and exercise BLAS `DGEMV` plus LAPACK `DGESV`, `DSYEV`, and `DPOTRF` from both C and Fortran call sites. The Octave acceptance fixture `test/wasm_blas_lapack_smoke.m` covers `A\b`, `eig`, `chol`, and matrix multiplication and is included by `test/wasm_runtime_smoke.m`; it cannot execute until the browser Octave interpreter is built. Keep the profile's reference backend marked pending until the hosted wasm32 ABI lane passes. OpenBLAS documents an Emscripten target, `WASM128_GENERIC`, with portable SIMD128 kernels; relaxed SIMD must remain disabled for broad browser compatibility. It remains a separate performance candidate, not the selected baseline. Recent Emscripten-forge work required additional C/Fortran ABI patches for OpenBLAS because wasm32 linkers enforce function signatures more strictly than native targets. OpenBLAS discussion [#6005](https://github.com/OpenMathLib/OpenBLAS/issues/6005) describes trailing CHARACTER hidden-length arguments and SUBROUTINE return-type mismatches that require explicit qualification. Reuse and audit the Emscripten-forge patches rather than assuming upstream OpenBLAS plus Flang is sufficient. SuiteSparse is needed for sparse factorization/solve; zlib for compressed MATLAB v5 MAT files; RapidJSON for JSON encode/decode. FFTW3 is optional but strongly recommended for FFT performance. HDF5 is deferred with MAT v7.3 support to avoid making the initial download larger. Use a single wasm32 integer ABI consistently across Octave, BLAS, and LAPACK.
3. **Configure:** configure Octave 11.3.0 against target-built dependencies only; audit against accidental host-library detection. Use the Emscripten host triple, enable `-fwasm-exceptions` consistently for all C++ objects and links, and disable docs, Java, OpenMP, Qt, FLTK, OpenGL, and Magick. Keep shared libraries enabled. Do not provide curl or HDF5 in the initial dependency prefix so network and MAT v7.3 support remain disabled. Octave requires C, C++, Fortran, BLAS, LAPACK, and PCRE. The initial profile additionally includes zlib, SuiteSparse, and RapidJSON for compressed MAT v5, sparse solves, and JSON support. FFTW is optional but strongly recommended. The wasm32 target has 32-bit pointers, so begin with Octave's 32-bit indexing configuration and a matching 32-bit BLAS integer ABI. Do not enable 64-bit indexing unless every numerical library and Fortran ABI has been built and tested for that interface.
4. **Runtime:** test interpreter, dense/sparse linear algebra, FFT, MAT-file persistence, and filesystem behavior in a browser-compatible runtime.
5. **Packaging:** separate mandatory core from optional assets; measure compressed transfer size, cold/warm startup, and peak memory.
7. **Reproducibility:** build twice on clean runners and compare normalized manifests.

## Proposed runtime architecture

- A dedicated Web Worker owns the Emscripten module and Octave interpreter.
- The page asynchronously initializes the core; use streaming instantiation where supported.
- Expose `ready`, `eval(code)`, `interrupt()`, and `terminate()`.
- Serialize evaluation requests through the worker.
- Fetch optional packages/assets as separately versioned artifacts and cache by content hash.
- Keep stdout, stderr, errors, and progress as separate message channels.

## Current artifacts

- `profiles/wasm-core.json`: feature contract.
- `util/probe_octave_wasm_toolchain.sh`: C/C++ and Flang/Fortran object ABI probe.
- `util/build_flang_wasm.sh`: reproducible build of the pinned patched Flang and WASM runtime.
- `util/wasm-deps.lock`: SHA-256-pinned candidate source archives for the minimal numerical/core dependency set; these are not yet certified as wasm32-compatible.
- `.github/workflows/wasm32-blas-lapack.yml`: dedicated wasm32 reference BLAS/LAPACK ABI and core-dependency build/smoke qualification lane.
- `util/build_wasm_reference_blas_lapack.sh`: reproducible, SHA-256-verified Netlib BLAS/LAPACK 3.12.1 cross-build.
- `util/test_wasm_blas_lapack_abi.sh` and `test/wasm_blas_lapack_abi_smoke.{c,f90}`: 32-bit integer, CHARACTER hidden-length, BLAS, and LAPACK ABI probes.
- `util/build_wasm_core_deps.sh`: SHA-256-verified static wasm32 builds of PCRE2 10.49, zlib 1.3.2, SuiteSparse 7.14.1, and RapidJSON 1.1.0 against the reference numerical libraries.
- `util/test_wasm_core_deps.sh` and `test/wasm_core_deps_smoke.cpp`: PCRE2 matching, zlib round-trip, RapidJSON parsing, AMD ordering, and UMFPACK solve smoke tests.
- `test/wasm_blas_lapack_smoke.m`: Octave-level backslash/eig/chol/matrix-multiply acceptance fixture; it is wired into the runtime smoke but awaits an actual Octave WASM interpreter.
- `util/test_flang_wasm_runtime.sh` and `test/flang_wasm_runtime_smoke.f90`: runtime ABI probes for descriptors and INTEGER(8)/I/O.
- `test/wasm_runtime_smoke.m`: Octave-level numerical and persistence contract.
- `.github/workflows/probe-wasm-toolchain.yml`: manually dispatched toolchain investigation; it does not claim to build Octave.

## Promotion criteria

Do not describe this as a usable runtime until numerical and browser runtime gates pass. Do not publish a size claim until the compressed core and startup timings are measured on a documented baseline.


## Fortran fallback

If the patched Flang runtime gate fails, evaluate Octave's documented F77
compiler-wrapper route using f2c plus the Emscripten C compiler. This may be
suitable for Netlib BLAS/LAPACK and other legacy F77 libraries, but it must not
be assumed to cover modern Fortran constructs in Octave or optional
dependencies. Keep the Flang runtime qualification as a separate test so the
fallback cannot silently hide an incomplete language/runtime implementation.


## Shared-library and dynamic-linking constraint

Octave's build system requires shared libraries; a static-only build is not a
valid shortcut. Emscripten supports a main module plus WebAssembly side modules
and runtime `dlopen`. Emscripten 5.0.7 changed the defaults so `-shared`
produces real side modules. The C++ DSO smoke test passes with `MAIN_MODULE=1`
and `SIDE_MODULE=2`, including `std::string`, `std::vector`, and exception
propagation. `MAIN_MODULE=2` failed because a C++ runtime symbol required by
the side module was not retained; use `MAIN_MODULE=1` as the initial
correctness baseline, then investigate a curated export set to reduce size.
The test uses `EMSCRIPTEN_KEEPALIVE` for symbols exported from DCE side
modules. The exact Octave library graph still needs qualification before
claiming package-level lazy loading. The first deliverable can keep optional Octave packages and native
MEX modules disabled while still shipping the mandatory shared-library set.


For OpenBLAS, use the portable `WASM128_GENERIC` target as the initial
performance candidate. Keep relaxed SIMD disabled: modules containing relaxed
SIMD instructions will not instantiate on browser engines that do not support
that proposal. A separate relaxed-SIMD artifact can be considered later after
feature detection and multi-browser testing.


## Embedded interpreter entry point

Octave 11.3 exposes an embedding path through `octave::cli_application` and
`octave::interpreter`. The application owns a persistent interpreter;
`interpreter::initialize()` performs one-time initialization and
`interpreter::eval_string(code, silent, parse_status, nargout)` evaluates
subsequent input strings. The WASM API shim should use that interface rather
than launching a fresh `octave-cli` process for each evaluation.

The shim should:
- Construct one `cli_application` with GUI, readline, site files, and user
  startup files disabled.
- Initialize the interpreter once and retain it for the worker lifetime.
- Export a small C ABI for `initialize`, `eval`, and `terminate`; keep
  interpreter calls serialized on the worker thread.
- Route normal output and diagnostics to distinct worker message channels.
- Convert interpreter parse/runtime errors into structured responses without
  terminating the worker.
- Avoid exposing C++ objects or Octave internal types across the JS/WASM ABI.

The exact initialization flags, output capture, exception behavior, and
repeated-evaluation semantics still require a compiled integration test.


The C++ DSO smoke harness produced approximately 8.3 MiB of WASM, 0.98 MiB
of JavaScript, and 109 KiB of preloaded data with debug flags and a full C++
runtime. This is only a toolchain test artifact, not an Octave size estimate.
All Octave C++ modules must use a consistent exception ABI; the qualification
script uses Clang's `-fwasm-exceptions` flag. Emscripten 5.0.7 selected its
legacy WebAssembly exception runtime in the smoke build. Attempting to override
the internal exception-mode setting from the command line was rejected, so the
standardized exception proposal remains unqualified and is a separate toolchain
configuration task.
