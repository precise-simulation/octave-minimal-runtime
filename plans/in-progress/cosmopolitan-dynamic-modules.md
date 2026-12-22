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
   then checks that only the self-contained DSO can load. The first hosted run
   is pending.
3. **Octave ABI inventory:** substantially complete from Octave 11.3.0 loader
   source and docs; a real native module's undefined-symbol inventory remains
   a useful confirmatory step.
4. **Architecture decision:** choose among a deliberately limited host-native
   bridge, a new portable worker API, or static registration. Keep arbitrary
   `.oct`/MEX loading rejected until the chosen path passes its acceptance
   tests.
5. **Prototype and qualification:** build a real nontrivial extension and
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
Octave-specific ABI requirements. The remaining empirical gate is the hosted
5.0.0 symbol-resolution probe; a successful result will close the host-loader
feasibility question and focus implementation on a new portable worker API or
build-time static registration.
