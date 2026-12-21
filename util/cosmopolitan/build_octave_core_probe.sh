#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 WORK_DIR" >&2
  exit 2
fi

readonly OCTAVE_VERSION="11.3.0"
readonly OCTAVE_ARCHIVE="octave-${OCTAVE_VERSION}.tar.xz"
readonly OCTAVE_SHA256="2b80f3149b2de6d1f4f2fcb4fe6515a17eb363b52111bf57b90f37bf6f5e12e1"
readonly OCTAVE_URL="https://ftp.gnu.org/gnu/octave/${OCTAVE_ARCHIVE}"
readonly COSMOPOLITAN_VERSION="5.0.0"
readonly COSMOCC_ARCHIVE="cosmocc-${COSMOPOLITAN_VERSION}.zip"
readonly COSMOCC_SHA256="a452a98100902479a8f36eda9c2b5f99556784127799609b01bb4cffc345efe0"
readonly COSMOCC_URL="https://github.com/jart/cosmopolitan/releases/download/${COSMOPOLITAN_VERSION}/${COSMOCC_ARCHIVE}"
readonly FAST_FLOAT_VERSION="9.0.0"
readonly FAST_FLOAT_ARCHIVE="fast_float-${FAST_FLOAT_VERSION}.tar.gz"
readonly FAST_FLOAT_SHA256="cfba46a91942ccf9261a442f3e07b7b3e08f59cf50cbcaeff2c442732f2441d7"
readonly FAST_FLOAT_URL="https://github.com/fastfloat/fast_float/archive/refs/tags/v${FAST_FLOAT_VERSION}.tar.gz"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/arch.sh"
repo_root="$(cd "$script_dir/../.." && pwd)"
lock_file="$repo_root/util/manylinux-deps.lock"
work_dir="$(mkdir -p "$1" && cd "$1" && pwd)"
download_dir="$work_dir/download"
toolchain_dir="${COSMOCC_TOOLCHAIN_DIR:-$work_dir/cosmocc}"
pcre_source_dir="$work_dir/pcre2-source"
pcre_build_dir="$work_dir/pcre2-build"
pcre_prefix="$work_dir/pcre2-prefix"
zlib_source_dir="$work_dir/zlib-source"
zlib_prefix="$work_dir/zlib-prefix"
fftw_source_dir="$work_dir/fftw-source"
fftw_double_build_dir="$work_dir/fftw-double-build"
fftw_float_build_dir="$work_dir/fftw-float-build"
fftw_prefix="$work_dir/fftw-prefix"
hdf5_source_dir="$work_dir/hdf5-source"
hdf5_build_dir="$work_dir/hdf5-build"
hdf5_prefix="$work_dir/hdf5-prefix"
qhull_source_dir="$work_dir/qhull-source"
qhull_build_dir="$work_dir/qhull-build"
openssl_source_dir="$work_dir/openssl-source"
openssl_prefix="$work_dir/openssl-prefix"
curl_source_dir="$work_dir/curl-source"
curl_build_dir="$work_dir/curl-build"
curl_prefix="$work_dir/curl-prefix"
rapidjson_source_dir="$work_dir/rapidjson-source"
fast_float_source_dir="$work_dir/fast-float-source"
octave_source_dir="$work_dir/octave-source"
octave_build_dir="$work_dir/octave-build"
output_dir="$work_dir/out"
evidence_dir="$work_dir/evidence"

for command_name in awk cmake cp curl file find grep make nm openssl perl python3 sha256sum sleep tail tar tee timeout tr unzip wc; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "required command is missing: $command_name" >&2
    exit 1
  }
done

jobs=2

rm -rf "$download_dir" "$pcre_source_dir" \
  "$pcre_build_dir" "$pcre_prefix" "$zlib_source_dir" "$zlib_prefix" \
  "$fftw_source_dir" "$fftw_double_build_dir" "$fftw_float_build_dir" \
  "$fftw_prefix" "$hdf5_source_dir" "$hdf5_build_dir" "$hdf5_prefix" \
  "$qhull_source_dir" "$qhull_build_dir" "$rapidjson_source_dir" \
  "$openssl_source_dir" "$openssl_prefix" "$curl_source_dir" "$curl_build_dir" "$curl_prefix" \
  "$fast_float_source_dir" "$octave_source_dir" \
  "$octave_build_dir" "$output_dir" "$evidence_dir"
if [[ -z "${COSMOCC_TOOLCHAIN_DIR:-}" ]]; then
  rm -rf "$toolchain_dir"
fi
mkdir -p "$download_dir" "$output_dir" "$evidence_dir"

if [[ -z "${COSMOCC_TOOLCHAIN_DIR:-}" ]]; then
  printf 'OCTAVE_CORE_STAGE=cosmocc-bootstrap begin\n'
  cosmocc_archive="$download_dir/$COSMOCC_ARCHIVE"
  curl --fail --location --retry 5 --retry-all-errors \
    --output "$cosmocc_archive" "$COSMOCC_URL"
  printf '%s  %s\n' "$COSMOCC_SHA256" "$cosmocc_archive" \
    | sha256sum --check --strict
  mkdir -p "$toolchain_dir"
  unzip -q "$cosmocc_archive" -d "$toolchain_dir"
  printf 'OCTAVE_CORE_STAGE=cosmocc-bootstrap pass\n'
fi

compiler="$toolchain_dir/bin/${COSMO_COMPILER_PREFIX}-cc"
cxx_compiler="$toolchain_dir/bin/${COSMO_COMPILER_PREFIX}-c++"
objcopy="$toolchain_dir/bin/${COSMO_BINUTILS_PREFIX}-objcopy"
openblas_library="${COSMO_OPENBLAS_LIBRARY:-}"
arpack_library="${COSMO_ARPACK_LIBRARY:-}"
f2c_root="${COSMO_F2C_ROOT:-}"
suitesparse_root="${COSMO_SUITESPARSE_ROOT:-}"
if [[ -z "$openblas_library" || -z "$arpack_library" || -z "$f2c_root" || -z "$suitesparse_root" ]]; then
  echo "COSMO_OPENBLAS_LIBRARY, COSMO_ARPACK_LIBRARY, COSMO_F2C_ROOT, and COSMO_SUITESPARSE_ROOT are required" >&2
  exit 2
fi
fort77="$f2c_root/host-bin/fort77"
host_f2c="$f2c_root/host-bin/f2c"
libf2c="$f2c_root/target/lib/libf2c.a"
libf2c_include="$f2c_root/target/include"
suitesparse_include="$suitesparse_root/include"
suitesparse_lib="$suitesparse_root/lib"
suitesparse_config_library="$suitesparse_lib/libsuitesparseconfig.a"
amd_library="$suitesparse_lib/libamd.a"
camd_library="$suitesparse_lib/libcamd.a"
colamd_library="$suitesparse_lib/libcolamd.a"
ccolamd_library="$suitesparse_lib/libccolamd.a"
cholmod_library="$suitesparse_lib/libcholmod.a"
umfpack_library="$suitesparse_lib/libumfpack.a"
fort77_wrapper="$work_dir/cosmo-fort77"
fort77_cc_wrapper="$work_dir/cosmo-f2c-cc"
chmod +x "$fort77" "$host_f2c"

(
  cd "$(dirname "$openblas_library")"
  sha256sum --check --strict "$(basename "$openblas_library").sha256"
)
(
  cd "$f2c_root"
  sha256sum --check --strict SHA256SUMS
)

for required_file in "$compiler" "$cxx_compiler" "$objcopy" \
    "$openblas_library" "$arpack_library" "$fort77" "$host_f2c" "$libf2c" \
    "$libf2c_include/f2c.h" "$suitesparse_root/SHA256SUMS" \
    "$suitesparse_include/umfpack.h" "$suitesparse_include/amd.h" \
    "$suitesparse_include/camd.h" "$suitesparse_include/colamd.h" \
    "$suitesparse_include/ccolamd.h" "$suitesparse_include/cholmod.h" \
    "$suitesparse_include/SuiteSparse_config.h" "$suitesparse_config_library" \
    "$amd_library" "$camd_library" "$colamd_library" "$ccolamd_library" \
    "$cholmod_library" "$umfpack_library"; do
  if [[ ! -e "$required_file" ]]; then
    echo "required Cosmopolitan/numerical artifact is missing: $required_file" >&2
    exit 1
  fi
done
(
  cd "$(dirname "$arpack_library")"
  sha256sum --check --strict "$(basename "$arpack_library").sha256"
)
(
  cd "$suitesparse_root"
  sha256sum --check --strict SHA256SUMS
)
printf 'OCTAVE_CORE_STAGE=qualified-dependencies pass\n'

printf 'OCTAVE_CORE_STAGE=suitesparse-cxx-link-smoke begin\n'
suitesparse_link_source="$work_dir/suitesparse-config-link-smoke.cc"
suitesparse_link_executable="$work_dir/suitesparse-config-link-smoke"
suitesparse_link_log="$evidence_dir/suitesparse-config-cxx-link.txt"
cat > "$suitesparse_link_source" <<'CPP'
extern "C" double SuiteSparse_time (void);

int
main (void)
{
  volatile auto suite_sparse_time = &SuiteSparse_time;
  return suite_sparse_time () < 0.0;
}
CPP
if ! "$cxx_compiler" -O2 -g0 "$suitesparse_link_source" \
    "$suitesparse_config_library" -lm -o "$suitesparse_link_executable" \
    > "$suitesparse_link_log" 2>&1; then
  cat "$suitesparse_link_log" >&2
  exit 1
fi
cat "$suitesparse_link_log"
printf 'OCTAVE_CORE_STAGE=suitesparse-cxx-link-smoke pass\n'

# Libtool's F77 tag exports CC as the tagged compiler when it invokes the
# compiler command.  fort77 also uses CC to select the C compiler for f2c's
# translated output, so invoking fort77 directly through libtool makes it call
# itself recursively on the generated C source.  Keep fort77 as the tagged F77
# driver, but reset its C backend at the wrapper boundary.  f2c COMMON blocks
# are emitted as tentative C definitions, so retain the pre-GCC-10 -fcommon
# semantics expected by this legacy Fortran translation path.
{
  printf '#!/usr/bin/env bash\n'
  printf 'exec %q -fcommon "$@"\n' "$compiler"
} > "$fort77_cc_wrapper"
chmod +x "$fort77_cc_wrapper"
{
  printf '#!/usr/bin/env bash\n'
  printf 'exec env CC=%q %q -R "$@"\n' "$fort77_cc_wrapper" "$fort77"
} > "$fort77_wrapper"
chmod +x "$fort77_wrapper"

# GCC does not implement libc++'s exclude_from_explicit_instantiation
# attribute.  Upstream libc++ falls back to always_inline, which is unsuitable
# for Octave's very large translation units and becomes a hard compiler error.
# This PoC is fully static, so the pinned libc++ archive can provide the explicit
# instantiations directly; suppress only the forced-inline fallback for
# Cosmopolitan GCC while retaining the normal hidden/ABI-tag annotations.
python3 - "$toolchain_dir/include/third_party/libcxx/__config" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
old = '''#  if __has_attribute(exclude_from_explicit_instantiation)
#    define _LIBCPP_EXCLUDE_FROM_EXPLICIT_INSTANTIATION __attribute__((__exclude_from_explicit_instantiation__))
#  else
// Try to approximate the effect of exclude_from_explicit_instantiation
// (which is that entities are not assumed to be provided by explicit
// template instantiations in the dylib) by always inlining those entities.
#    define _LIBCPP_EXCLUDE_FROM_EXPLICIT_INSTANTIATION _LIBCPP_ALWAYS_INLINE
#  endif'''
new = '''#  if __has_attribute(exclude_from_explicit_instantiation)
#    define _LIBCPP_EXCLUDE_FROM_EXPLICIT_INSTANTIATION __attribute__((__exclude_from_explicit_instantiation__))
#  elif defined(__COSMOPOLITAN__) && defined(__GNUC__) && !defined(__clang__)
// A fully static Cosmopolitan consumer can use libc++'s explicit
// instantiations directly.  Avoid the always_inline fallback for GCC because
// large Octave translation units exceed GCC's mandatory-inlining limits.
#    define _LIBCPP_EXCLUDE_FROM_EXPLICIT_INSTANTIATION
#  else
// Try to approximate the effect of exclude_from_explicit_instantiation
// (which is that entities are not assumed to be provided by explicit
// template instantiations in the dylib) by always inlining those entities.
#    define _LIBCPP_EXCLUDE_FROM_EXPLICIT_INSTANTIATION _LIBCPP_ALWAYS_INLINE
#  endif'''
count = text.count(old)
if count != 1:
    raise SystemExit(f"expected one libc++ explicit-instantiation fallback, found {count}")
path.write_text(text.replace(old, new), encoding="utf-8")
PY
printf 'OCTAVE_CORE_STAGE=libcxx-static-gcc-inline-fallback pass\n'

lock_line="$(
  awk -F '\t' '
    $1 == "pcre2" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r pcre_name pcre_version pcre_archive pcre_sha256 pcre_url <<<"$lock_line"

pcre_download="$download_dir/$pcre_archive"
curl --fail --location --retry 5 --retry-all-errors --output "$pcre_download" "$pcre_url"
printf '%s  %s\n' "$pcre_sha256" "$pcre_download" | sha256sum --check --strict
mkdir -p "$pcre_source_dir" "$pcre_build_dir" "$pcre_prefix"
tar -xzf "$pcre_download" -C "$pcre_source_dir" --strip-components=1

export LC_ALL=C
export LANG=C
export SOURCE_DATE_EPOCH=0

(
  cd "$pcre_build_dir"
  printf 'OCTAVE_CORE_STAGE=pcre2-configure begin\n'
  CC="$compiler" CFLAGS="-O2" \
    "$pcre_source_dir/configure" \
      --prefix="$pcre_prefix" \
      --disable-shared \
      --enable-static \
      --enable-pcre2-8 \
      --disable-pcre2-16 \
      --disable-pcre2-32 \
      --enable-unicode \
      --disable-jit \
      --disable-pcre2grep-libz \
      --disable-pcre2grep-libbz2 \
      --disable-pcre2test-libreadline \
    > "$evidence_dir/pcre2-configure.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/pcre2-configure.txt" >&2; exit 1; }
  printf 'OCTAVE_CORE_STAGE=pcre2-configure pass\n'
  printf 'OCTAVE_CORE_STAGE=pcre2-build begin\n'
  make -j"$jobs" > "$evidence_dir/pcre2-build.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/pcre2-build.txt" >&2; exit 1; }
  make install > "$evidence_dir/pcre2-install.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/pcre2-install.txt" >&2; exit 1; }
  printf 'OCTAVE_CORE_STAGE=pcre2-build pass\n'
)

pcre_library="$pcre_prefix/lib/libpcre2-8.a"
if [[ ! -f "$pcre_library" ]]; then
  echo "PCRE2 static library was not produced: $pcre_library" >&2
  exit 1
fi

zlib_lock_line="$(
  awk -F '\t' '
    $1 == "zlib" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r zlib_name zlib_version zlib_archive zlib_sha256 zlib_url <<<"$zlib_lock_line"
zlib_download="$download_dir/$zlib_archive"
curl --fail --location --retry 5 --retry-all-errors --output "$zlib_download" "$zlib_url"
printf '%s  %s\n' "$zlib_sha256" "$zlib_download" | sha256sum --check --strict
mkdir -p "$zlib_source_dir" "$zlib_prefix"
tar -xzf "$zlib_download" -C "$zlib_source_dir" --strip-components=1
(
  cd "$zlib_source_dir"
  printf 'OCTAVE_CORE_STAGE=zlib-configure begin\n'
  CC="$compiler" CFLAGS="-O2" ./configure --static --prefix="$zlib_prefix" \
    > "$evidence_dir/zlib-configure.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/zlib-configure.txt" >&2; exit 1; }
  printf 'OCTAVE_CORE_STAGE=zlib-configure pass\n'
  printf 'OCTAVE_CORE_STAGE=zlib-build begin\n'
  make -j"$jobs" > "$evidence_dir/zlib-build.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/zlib-build.txt" >&2; exit 1; }
  make install > "$evidence_dir/zlib-install.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/zlib-install.txt" >&2; exit 1; }
  printf 'OCTAVE_CORE_STAGE=zlib-build pass\n'
)
zlib_library="$zlib_prefix/lib/libz.a"
if [[ ! -f "$zlib_library" || ! -f "$zlib_prefix/include/zlib.h" ]]; then
  echo "zlib static integration payload was not produced" >&2
  exit 1
fi

fftw_lock_line="$(
  awk -F '\t' '
    $1 == "fftw" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r fftw_name fftw_version fftw_archive fftw_sha256 fftw_url <<<"$fftw_lock_line"
fftw_download="$download_dir/$fftw_archive"
curl --fail --location --retry 5 --retry-all-errors --output "$fftw_download" "$fftw_url"
printf '%s  %s\n' "$fftw_sha256" "$fftw_download" | sha256sum --check --strict
mkdir -p "$fftw_source_dir" "$fftw_double_build_dir" "$fftw_float_build_dir" "$fftw_prefix"
tar -xzf "$fftw_download" -C "$fftw_source_dir" --strip-components=1

build_fftw_variant() {
  local variant="$1"
  local build_dir="$2"
  shift 2
  (
    cd "$build_dir"
    printf 'OCTAVE_CORE_STAGE=fftw-%s-configure begin\n' "$variant"
    CC="$compiler" CFLAGS="-O2 -g0" \
      "$fftw_source_dir/configure" \
        --prefix="$fftw_prefix" \
        --disable-shared \
        --enable-static \
        --disable-threads \
        --disable-openmp \
        --disable-mpi \
        --disable-fortran \
        "${COSMO_FFTW_CONFIGURE_ARGS[@]}" \
        "$@" \
      > "$evidence_dir/fftw-$variant-configure.txt" 2>&1 \
      || { tail -n 200 "$evidence_dir/fftw-$variant-configure.txt" >&2; exit 1; }
    printf 'OCTAVE_CORE_STAGE=fftw-%s-configure pass\n' "$variant"
    printf 'OCTAVE_CORE_STAGE=fftw-%s-build begin\n' "$variant"
    make -j"$jobs" > "$evidence_dir/fftw-$variant-build.txt" 2>&1 \
      || { tail -n 200 "$evidence_dir/fftw-$variant-build.txt" >&2; exit 1; }
    make install > "$evidence_dir/fftw-$variant-install.txt" 2>&1 \
      || { tail -n 200 "$evidence_dir/fftw-$variant-install.txt" >&2; exit 1; }
    printf 'OCTAVE_CORE_STAGE=fftw-%s-build pass\n' "$variant"
  )
}

build_fftw_variant double "$fftw_double_build_dir"
build_fftw_variant float "$fftw_float_build_dir" --enable-float

fftw_library="$fftw_prefix/lib/libfftw3.a"
fftwf_library="$fftw_prefix/lib/libfftw3f.a"
if [[ ! -f "$fftw_library" || ! -f "$fftwf_library" \
    || ! -f "$fftw_prefix/include/fftw3.h" ]]; then
  echo "FFTW static integration payload was not produced" >&2
  exit 1
fi

hdf5_lock_line="$(
  awk -F '\t' '
    $1 == "hdf5" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r hdf5_name hdf5_version hdf5_archive hdf5_sha256 hdf5_url <<<"$hdf5_lock_line"
hdf5_download="$download_dir/$hdf5_archive"
curl --fail --location --retry 5 --retry-all-errors --output "$hdf5_download" "$hdf5_url"
printf '%s  %s\n' "$hdf5_sha256" "$hdf5_download" | sha256sum --check --strict
mkdir -p "$hdf5_source_dir" "$hdf5_build_dir" "$hdf5_prefix"
# The HDF5 release archive is rooted at ./hdf5-VERSION/, so strip both the
# leading dot component and the version directory to place configure at the
# source root used below.
tar -xzf "$hdf5_download" -C "$hdf5_source_dir" --strip-components=2
if [[ ! -x "$hdf5_source_dir/configure" ]]; then
  echo "HDF5 source archive did not expose the expected configure script" >&2
  exit 1
fi

# HDF5 compiles its dynamic plugin loader into libhdf5 even for static-only
# builds.  The Cosmopolitan runtime deliberately has no arbitrary dynamic
# loader, so make the plugin hooks inert while retaining built-in filters such
# as zlib.  Cosmopolitan 5.0.0 also declares x86-64 fenv_t as an 8-byte pointer
# while fegetenv writes the 28-byte x87 environment plus MXCSR through it.
# HDF5's native-float initializer uses a stack fenv_t with feholdexcept, which
# therefore corrupts the stack before Octave reaches main.  Keep HDF5's normal
# native float/double/long-double detection, but skip only the protective
# floating-environment save/restore on x86-64 Cosmopolitan; AArch64 keeps the
# upstream fenv path so the target is qualified rather than inheriting an
# x86-specific workaround.
python3 - "$hdf5_source_dir/src/H5PLpkg.h" "$hdf5_source_dir/src/H5PLint.c" \
    "$hdf5_source_dir/src/H5Tinit_float.c" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
old = "#ifdef H5_HAVE_WIN32_API\n"
new = r'''#if defined(__COSMOPOLITAN__)

/* Cosmopolitan Octave is a static no-loader runtime. */
#define H5PL_PATH_SEPARATOR     ":"
#define H5PL_HANDLE             void *
#define H5PL_OPEN_DLIB(S)       NULL
#define H5PL_GET_LIB_FUNC(H, N) NULL
#define H5PL_CLOSE_LIB(H)       ((void)0)
#define H5PL_CLR_ERROR

typedef H5PL_type_t (*H5PL_get_plugin_type_t)(void);
typedef const void *(*H5PL_get_plugin_info_t)(void);

#elif defined(H5_HAVE_WIN32_API)
'''
if text.count(old) != 1:
    raise SystemExit(f"expected one HDF5 plugin platform branch, found {text.count(old)}")
path.write_text(text.replace(old, new, 1), encoding="utf-8")

path = Path(sys.argv[2])
text = path.read_text(encoding="utf-8")
mask_old = "static unsigned int H5PL_plugin_control_mask_g = H5PL_ALL_PLUGIN;"
mask_new = r'''#if defined(__COSMOPOLITAN__)
static unsigned int H5PL_plugin_control_mask_g = 0;
#else
static unsigned int H5PL_plugin_control_mask_g = H5PL_ALL_PLUGIN;
#endif'''
allow_old = "static bool H5PL_allow_plugins_g = true;"
allow_new = r'''#if defined(__COSMOPOLITAN__)
static bool H5PL_allow_plugins_g = false;
#else
static bool H5PL_allow_plugins_g = true;
#endif'''
for old, new, description in (
    (mask_old, mask_new, "HDF5 plugin control mask"),
    (allow_old, allow_new, "HDF5 plugin allow flag"),
):
    if text.count(old) != 1:
        raise SystemExit(f"expected one {description}, found {text.count(old)}")
    text = text.replace(old, new, 1)
path.write_text(text, encoding="utf-8")

path = Path(sys.argv[3])
text = path.read_text(encoding="utf-8")
replacements = (
    (
        """    fenv_t           saved_fenv;
    H5T_fpoint_det_t det;
""",
        """#if !(defined(__COSMOPOLITAN__) && defined(__x86_64__))
    fenv_t           saved_fenv;
#endif
    H5T_fpoint_det_t det;
""",
        "HDF5 native-float fenv declaration",
    ),
    (
        """    /* Turn off floating-point exceptions while initializing to avoid
     * tripping over signaling NaNs while looking at "don't care" bits.
     */
    if (feholdexcept(&saved_fenv) != 0)
        HSYS_GOTO_ERROR(H5E_DATATYPE, H5E_CANTSET, FAIL, "can't save floating-point environment");
""",
        """#if !(defined(__COSMOPOLITAN__) && defined(__x86_64__))
    /* Turn off floating-point exceptions while initializing to avoid
     * tripping over signaling NaNs while looking at "don't care" bits.
     */
    if (feholdexcept(&saved_fenv) != 0)
        HSYS_GOTO_ERROR(H5E_DATATYPE, H5E_CANTSET, FAIL, "can't save floating-point environment");
#endif
""",
        "HDF5 native-float fenv save",
    ),
    (
        """    /* Clear any FE_INVALID exceptions from NaN handling */
    if (feclearexcept(FE_INVALID) != 0)
        HSYS_GOTO_ERROR(H5E_DATATYPE, H5E_CANTSET, FAIL, "can't clear floating-point exceptions");

    /* Restore the original environment */
    if (feupdateenv(&saved_fenv) != 0)
        HSYS_GOTO_ERROR(H5E_DATATYPE, H5E_CANTSET, FAIL, "can't restore floating-point environment");
""",
        """#if !(defined(__COSMOPOLITAN__) && defined(__x86_64__))
    /* Clear any FE_INVALID exceptions from NaN handling */
    if (feclearexcept(FE_INVALID) != 0)
        HSYS_GOTO_ERROR(H5E_DATATYPE, H5E_CANTSET, FAIL, "can't clear floating-point exceptions");

    /* Restore the original environment */
    if (feupdateenv(&saved_fenv) != 0)
        HSYS_GOTO_ERROR(H5E_DATATYPE, H5E_CANTSET, FAIL, "can't restore floating-point environment");
#endif
""",
        "HDF5 native-float fenv restore",
    ),
)
for old, new, description in replacements:
    if text.count(old) != 1:
        raise SystemExit(f"expected one {description}, found {text.count(old)}")
    text = text.replace(old, new, 1)
path.write_text(text, encoding="utf-8")
PY
printf 'OCTAVE_CORE_STAGE=hdf5-static-plugin-loader-disabled pass\n'
printf 'OCTAVE_CORE_STAGE=hdf5-cosmopolitan-fenv-guard pass\n'
(
  cd "$hdf5_build_dir"
  printf 'OCTAVE_CORE_STAGE=hdf5-configure begin\n'
  CC="$compiler" CXX="$cxx_compiler" CFLAGS="-O2 -g0" \
    CPPFLAGS="-I$zlib_prefix/include" LDFLAGS="-L$zlib_prefix/lib" \
    "$hdf5_source_dir/configure" \
      --prefix="$hdf5_prefix" \
      --disable-shared \
      --enable-static \
      --disable-fortran \
      --disable-cxx \
      --disable-java \
      --disable-hl \
      --disable-tests \
      --disable-tools \
      --disable-threadsafe \
      --disable-parallel \
      --disable-subfiling-vfd \
      --disable-direct-vfd \
      --disable-mirror-vfd \
      --disable-ros3-vfd \
      --without-szlib \
      --with-zlib="$zlib_prefix" \
      --enable-deprecated-symbols \
    > "$evidence_dir/hdf5-configure.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/hdf5-configure.txt" >&2; exit 1; }
  printf 'OCTAVE_CORE_STAGE=hdf5-configure pass\n'
  printf 'OCTAVE_CORE_STAGE=hdf5-build begin\n'
  make -j"$jobs" > "$evidence_dir/hdf5-build.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/hdf5-build.txt" >&2; exit 1; }
  make install > "$evidence_dir/hdf5-install.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/hdf5-install.txt" >&2; exit 1; }
  printf 'OCTAVE_CORE_STAGE=hdf5-build pass\n'
)
hdf5_library="$hdf5_prefix/lib/libhdf5.a"
if [[ ! -f "$hdf5_library" || ! -f "$hdf5_prefix/include/hdf5.h" ]]; then
  echo "HDF5 static integration payload was not produced" >&2
  exit 1
fi
hdf5_undefined_symbols="$evidence_dir/hdf5-undefined-symbols.txt"
if ! nm -u "$hdf5_library" > "$hdf5_undefined_symbols"; then
  echo "unable to inspect HDF5 static archive undefined symbols" >&2
  exit 1
fi
if grep -E '[[:space:]](dlopen|dlsym|dlclose|dlerror)$' "$hdf5_undefined_symbols" >/dev/null; then
  echo "HDF5 static archive unexpectedly retains dynamic-loader references" >&2
  grep -E '[[:space:]](dlopen|dlsym|dlclose|dlerror)$' "$hdf5_undefined_symbols" >&2
  exit 1
fi
hdf5_smoke_source="$work_dir/hdf5-runtime-smoke.c"
hdf5_smoke_ape="$work_dir/hdf5-runtime-smoke.com"
cat > "$hdf5_smoke_source" <<'EOF'
#include <hdf5.h>
#include <stdio.h>

int
main (void)
{
  if (H5open () < 0)
    return 1;

  if (H5T_NATIVE_DOUBLE < 0)
    return 2;

  if (H5close () < 0)
    return 3;

  puts ("HDF5_RUNTIME_SMOKE=pass");
  return 0;
}
EOF
"$compiler" -O2 -g0 -I"$hdf5_prefix/include" "$hdf5_smoke_source" "$hdf5_library" "$zlib_library" -lm -o "$hdf5_smoke_ape" > "$evidence_dir/hdf5-runtime-smoke-build.txt" 2>&1 || { cat "$evidence_dir/hdf5-runtime-smoke-build.txt" >&2; exit 1; }
if ! cosmo_run_ape "$toolchain_dir" "$hdf5_smoke_ape" > "$evidence_dir/hdf5-runtime-smoke.txt" 2>&1; then
  cat "$evidence_dir/hdf5-runtime-smoke.txt" >&2
  exit 1
fi
grep -Fqx 'HDF5_RUNTIME_SMOKE=pass' "$evidence_dir/hdf5-runtime-smoke.txt" || { cat "$evidence_dir/hdf5-runtime-smoke.txt" >&2; exit 1; }
printf 'OCTAVE_CORE_STAGE=hdf5-runtime-smoke pass\n'

qhull_lock_line="$(
  awk -F '\t' '
    $1 == "qhull" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r qhull_name qhull_version qhull_archive qhull_sha256 qhull_url <<<"$qhull_lock_line"
qhull_download="$download_dir/$qhull_archive"
curl --fail --location --retry 5 --retry-all-errors --output "$qhull_download" "$qhull_url"
printf '%s  %s\n' "$qhull_sha256" "$qhull_download" | sha256sum --check --strict
mkdir -p "$qhull_source_dir" "$qhull_build_dir"
tar -xzf "$qhull_download" -C "$qhull_source_dir" --strip-components=1
printf 'OCTAVE_CORE_STAGE=qhull-configure begin\n'
cmake -S "$qhull_source_dir" -B "$qhull_build_dir" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER="$compiler" \
  -DCMAKE_CXX_COMPILER="$cxx_compiler" \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_STATIC_LIBS=ON \
  -DLINK_APPS_SHARED=OFF \
  > "$evidence_dir/qhull-configure.txt" 2>&1 \
  || { tail -n 200 "$evidence_dir/qhull-configure.txt" >&2; exit 1; }
printf 'OCTAVE_CORE_STAGE=qhull-configure pass\n'
printf 'OCTAVE_CORE_STAGE=qhull-build begin\n'
cmake --build "$qhull_build_dir" --target qhullstatic_r --parallel "$jobs" \
  > "$evidence_dir/qhull-build.txt" 2>&1 \
  || { tail -n 200 "$evidence_dir/qhull-build.txt" >&2; exit 1; }
printf 'OCTAVE_CORE_STAGE=qhull-build pass\n'
qhull_library="$qhull_build_dir/libqhullstatic_r.a"
if [[ ! -f "$qhull_library" \
    || ! -f "$qhull_source_dir/src/libqhull_r/libqhull_r.h" ]]; then
  echo "Qhull static integration payload was not produced" >&2
  exit 1
fi
if ! nm -g --defined-only "$qhull_library" | grep -E '[[:space:]]qh_qhull$' >/dev/null; then
  echo "Qhull static archive did not export qh_qhull" >&2
  exit 1
fi

openssl_lock_line="$(
  awk -F '\t' '
    $1 == "openssl" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r openssl_name openssl_version openssl_archive openssl_sha256 openssl_url <<<"$openssl_lock_line"
openssl_download="$download_dir/$openssl_archive"
curl --fail --location --retry 5 --retry-all-errors --output "$openssl_download" "$openssl_url"
printf '%s  %s\n' "$openssl_sha256" "$openssl_download" | sha256sum --check --strict
mkdir -p "$openssl_source_dir" "$openssl_prefix"
tar -xzf "$openssl_download" -C "$openssl_source_dir" --strip-components=1

# OpenSSL's getrandom path is normally selected only for native Linux/BSD
# targets.  Cosmopolitan provides getrandom directly across APE hosts, so use
# it instead of Linux syscall-number dispatch or a host-specific /dev source.
python3 - "$openssl_source_dir/providers/implementations/rands/seeding/rand_unix.c" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
include_old = '''#ifdef __linux
#include <sys/syscall.h>'''
include_new = '''#if defined(__COSMOPOLITAN__)
#include <sys/random.h>
#endif

#ifdef __linux
#include <sys/syscall.h>'''
random_old = '''#if defined(__linux) && defined(__NR_getrandom)
    return syscall(__NR_getrandom, buf, buflen, 0);'''
random_new = '''#if defined(__COSMOPOLITAN__)
    return getrandom(buf, buflen, 0);
#elif defined(__linux) && defined(__NR_getrandom)
    return syscall(__NR_getrandom, buf, buflen, 0);'''
for old, new, description in (
    (include_old, include_new, "OpenSSL Cosmopolitan getrandom include"),
    (random_old, random_new, "OpenSSL Cosmopolitan getrandom call"),
):
    if text.count(old) != 1:
        raise SystemExit(f"expected one {description} anchor, found {text.count(old)}")
    text = text.replace(old, new, 1)
path.write_text(text, encoding="utf-8")
PY
printf 'OCTAVE_CORE_STAGE=openssl-cosmopolitan-random-rewrite pass\n'

(
  cd "$openssl_source_dir"
  printf 'OCTAVE_CORE_STAGE=openssl-configure begin\n'
  CC="$compiler" CXX="$cxx_compiler" \
    ./Configure "$COSMO_OPENSSL_TARGET" \
      --prefix="$openssl_prefix" \
      --libdir=lib \
      --openssldir="$openssl_prefix/ssl" \
      --with-rand-seed=getrandom \
      no-shared \
      no-module \
      no-dso \
      no-dynamic-engine \
      no-engine \
      no-pic \
      no-asm \
      no-async \
      no-secure-memory \
      no-tests \
      no-legacy \
      no-autoload-config \
      no-comp \
    > "$evidence_dir/openssl-configure.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/openssl-configure.txt" >&2; exit 1; }
  printf 'OCTAVE_CORE_STAGE=openssl-configure pass\n'
  printf 'OCTAVE_CORE_STAGE=openssl-build begin\n'
  make -j"$jobs" > "$evidence_dir/openssl-build.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/openssl-build.txt" >&2; exit 1; }
  make install_sw > "$evidence_dir/openssl-install.txt" 2>&1 \
    || { tail -n 200 "$evidence_dir/openssl-install.txt" >&2; exit 1; }
  printf 'OCTAVE_CORE_STAGE=openssl-build pass\n'
)
openssl_ssl_library="$openssl_prefix/lib/libssl.a"
openssl_crypto_library="$openssl_prefix/lib/libcrypto.a"
if [[ ! -f "$openssl_ssl_library" || ! -f "$openssl_crypto_library" \
    || ! -f "$openssl_prefix/include/openssl/ssl.h" ]]; then
  echo "OpenSSL static integration payload was not produced" >&2
  exit 1
fi
openssl_undefined_symbols="$evidence_dir/openssl-undefined-symbols.txt"
if ! nm -u "$openssl_ssl_library" "$openssl_crypto_library" > "$openssl_undefined_symbols"; then
  echo "unable to inspect OpenSSL static archive undefined symbols" >&2
  exit 1
fi
if grep -E '[[:space:]](dlopen|dlsym|dlclose|dlerror)$' "$openssl_undefined_symbols" >/dev/null; then
  echo "OpenSSL static archives unexpectedly retain dynamic-loader references" >&2
  grep -E '[[:space:]](dlopen|dlsym|dlclose|dlerror)$' "$openssl_undefined_symbols" >&2
  exit 1
fi

curl_lock_line="$(
  awk -F '\t' '
    $1 == "curl" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r curl_name curl_version curl_archive curl_sha256 curl_url <<<"$curl_lock_line"
curl_download="$download_dir/$curl_archive"
curl --fail --location --retry 5 --retry-all-errors --output "$curl_download" "$curl_url"
printf '%s  %s\n' "$curl_sha256" "$curl_download" | sha256sum --check --strict
mkdir -p "$curl_source_dir" "$curl_build_dir" "$curl_prefix"
tar -xf "$curl_download" -C "$curl_source_dir" --strip-components=1
printf 'OCTAVE_CORE_STAGE=curl-configure begin\n'
cmake -S "$curl_source_dir" -B "$curl_build_dir" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$curl_prefix" \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_C_COMPILER="$compiler" \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_STATIC_LIBS=ON \
  -DBUILD_CURL_EXE=OFF \
  -DBUILD_EXAMPLES=OFF \
  -DBUILD_TESTING=OFF \
  -DBUILD_LIBCURL_DOCS=OFF \
  -DBUILD_MISC_DOCS=OFF \
  -DCURL_ENABLE_SSL=ON \
  -DCURL_USE_OPENSSL=ON \
  -DOPENSSL_ROOT_DIR="$openssl_prefix" \
  -DOPENSSL_USE_STATIC_LIBS=TRUE \
  "-DCMAKE_PREFIX_PATH=$openssl_prefix;$zlib_prefix" \
  -DCURL_ZLIB=ON \
  -DZLIB_ROOT="$zlib_prefix" \
  -DCURL_USE_LIBPSL=OFF \
  -DCURL_USE_LIBSSH2=OFF \
  -DCURL_USE_GSSAPI=OFF \
  -DCURL_BROTLI=OFF \
  -DCURL_ZSTD=OFF \
  -DUSE_LIBIDN2=OFF \
  -DUSE_NGHTTP2=OFF \
  -DUSE_NGTCP2=OFF \
  -DUSE_QUICHE=OFF \
  -DCURL_DISABLE_FILE=OFF \
  -DCURL_DISABLE_HTTP=OFF \
  -DCURL_DISABLE_FTP=OFF \
  -DCURL_DISABLE_IPFS=ON \
  -DCURL_DISABLE_WEBSOCKETS=ON \
  -DCURL_DISABLE_LDAP=ON \
  -DCURL_DISABLE_LDAPS=ON \
  -DCURL_DISABLE_RTSP=ON \
  -DCURL_DISABLE_DICT=ON \
  -DCURL_DISABLE_TELNET=ON \
  -DCURL_DISABLE_TFTP=ON \
  -DCURL_DISABLE_POP3=ON \
  -DCURL_DISABLE_IMAP=ON \
  -DCURL_DISABLE_SMTP=ON \
  -DCURL_DISABLE_GOPHER=ON \
  -DCURL_DISABLE_MQTT=ON \
  -DCURL_DISABLE_OPENSSL_AUTO_LOAD_CONFIG=ON \
  -DCURL_CA_BUNDLE=none \
  -DCURL_CA_PATH=none \
  > "$evidence_dir/curl-configure.txt" 2>&1 \
  || { tail -n 200 "$evidence_dir/curl-configure.txt" >&2; exit 1; }
printf 'OCTAVE_CORE_STAGE=curl-configure pass\n'
printf 'OCTAVE_CORE_STAGE=curl-build begin\n'
cmake --build "$curl_build_dir" --parallel "$jobs" \
  > "$evidence_dir/curl-build.txt" 2>&1 \
  || { tail -n 200 "$evidence_dir/curl-build.txt" >&2; exit 1; }
cmake --install "$curl_build_dir" \
  > "$evidence_dir/curl-install.txt" 2>&1 \
  || { tail -n 200 "$evidence_dir/curl-install.txt" >&2; exit 1; }
printf 'OCTAVE_CORE_STAGE=curl-build pass\n'
curl_library="$curl_prefix/lib/libcurl.a"
if [[ ! -f "$curl_library" || ! -f "$curl_prefix/include/curl/curl.h" ]]; then
  echo "curl static integration payload was not produced" >&2
  exit 1
fi
curl_undefined_symbols="$evidence_dir/curl-undefined-symbols.txt"
if ! nm -u "$curl_library" > "$curl_undefined_symbols"; then
  echo "unable to inspect curl static archive undefined symbols" >&2
  exit 1
fi
if grep -E '[[:space:]](dlopen|dlsym|dlclose|dlerror)$' "$curl_undefined_symbols" >/dev/null; then
  echo "curl static archive unexpectedly retains dynamic-loader references" >&2
  grep -E '[[:space:]](dlopen|dlsym|dlclose|dlerror)$' "$curl_undefined_symbols" >&2
  exit 1
fi

rapidjson_lock_line="$(
  awk -F '\t' '
    $1 == "rapidjson" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r rapidjson_name rapidjson_version rapidjson_archive rapidjson_sha256 rapidjson_url <<<"$rapidjson_lock_line"
rapidjson_download="$download_dir/$rapidjson_archive"
curl --fail --location --retry 5 --retry-all-errors --output "$rapidjson_download" "$rapidjson_url"
printf '%s  %s\n' "$rapidjson_sha256" "$rapidjson_download" | sha256sum --check --strict
mkdir -p "$rapidjson_source_dir"
tar -xzf "$rapidjson_download" -C "$rapidjson_source_dir" --strip-components=1
if [[ ! -f "$rapidjson_source_dir/include/rapidjson/rapidjson.h" ]]; then
  echo "RapidJSON headers were not produced by the pinned source archive" >&2
  exit 1
fi

# RapidJSON 1.1.0 defines GenericStringRef's copy-assignment operator inline
# even though both data members are const.  Newer GCC diagnoses the assignment
# to the const length member while parsing the template body.  Keep the pinned
# source version, but apply the same semantic fix used by maintained packages:
# make the already-invalid assignment operator a private declaration instead of
# compiling an impossible definition.
python3 - "$rapidjson_source_dir/include/rapidjson/document.h" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")

public_assignment = """    GenericStringRef& operator=(const GenericStringRef& rhs) { s = rhs.s; length = rhs.length; }\n\n"""
private_anchor = """    template<SizeType N>\n    GenericStringRef(CharType (&str)[N]) /* = delete */;\n"""
private_assignment = """    template<SizeType N>\n    GenericStringRef(CharType (&str)[N]) /* = delete */;\n    //! Copy assignment operator not permitted - immutable type\n    GenericStringRef& operator=(const GenericStringRef& rhs) /* = delete */;\n"""

if text.count(public_assignment) != 1:
    raise SystemExit("expected one RapidJSON GenericStringRef assignment definition")
if text.count(private_anchor) != 1:
    raise SystemExit("expected one RapidJSON GenericStringRef private constructor anchor")

text = text.replace(public_assignment, "", 1)
text = text.replace(private_anchor, private_assignment, 1)
path.write_text(text, encoding="utf-8")
PY

printf 'OCTAVE_CORE_STAGE=rapidjson-cxx-compile-smoke begin\n'
rapidjson_smoke_source="$work_dir/rapidjson-compile-smoke.cc"
rapidjson_smoke_object="$work_dir/rapidjson-compile-smoke.o"
cat > "$rapidjson_smoke_source" <<'CPP'
#include <rapidjson/document.h>

int
main ()
{
  rapidjson::Document document;
  document.Parse ("{\"value\":1}");
  return document.HasParseError () || ! document.HasMember ("value");
}
CPP
"$cxx_compiler" -O2 -g0 -I"$rapidjson_source_dir/include" \
  -c "$rapidjson_smoke_source" -o "$rapidjson_smoke_object"
printf 'OCTAVE_CORE_STAGE=rapidjson-cxx-compile-smoke pass\n'

printf 'OCTAVE_CORE_STAGE=fast-float-bootstrap begin\n'
fast_float_download="$download_dir/$FAST_FLOAT_ARCHIVE"
curl --fail --location --retry 5 --retry-all-errors \
  --output "$fast_float_download" "$FAST_FLOAT_URL"
printf '%s  %s\n' "$FAST_FLOAT_SHA256" "$fast_float_download" \
  | sha256sum --check --strict
mkdir -p "$fast_float_source_dir"
tar -xzf "$fast_float_download" -C "$fast_float_source_dir" --strip-components=1
if [[ ! -f "$fast_float_source_dir/include/fast_float/fast_float.h" ]]; then
  echo "fast_float header was not produced by the pinned source archive" >&2
  exit 1
fi
printf 'OCTAVE_CORE_STAGE=fast-float-bootstrap pass\n'

octave_download="$download_dir/$OCTAVE_ARCHIVE"
curl --fail --location --retry 5 --retry-all-errors --output "$octave_download" "$OCTAVE_URL"
printf '%s  %s\n' "$OCTAVE_SHA256" "$octave_download" | sha256sum --check --strict
mkdir -p "$octave_source_dir" "$octave_build_dir"
tar -xJf "$octave_download" -C "$octave_source_dir" --strip-components=1

python3 - "$octave_source_dir/configure.ac" "$octave_source_dir/configure" \
    "$octave_source_dir/m4/acinclude.m4" <<'PY'
import os
from pathlib import Path
import sys

configure_ac = Path(sys.argv[1])
configure = Path(sys.argv[2])
acinclude = Path(sys.argv[3])

def replace_once(path, old, new, description):
    original_stat = path.stat()
    text = path.read_text(encoding="utf-8")
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"{path}: expected one {description}, found {count}")
    path.write_text(text.replace(old, new), encoding="utf-8")
    os.utime(path, ns=(original_stat.st_atime_ns, original_stat.st_mtime_ns))

replace_once(
    configure_ac,
    '''else
  SHARED_LIBS=no
  # Note: Octave doesn't build currently without shared libraries.  And it
  #       might not work or make sense at all to build static Octave libraries.
  #       All existing logic for this use-case is still in place in case
  #       someone would like to base on that to build static versions of the
  #       libraries.
  AC_MSG_ERROR([Building shared libraries is required!])
fi''',
    '''else
  SHARED_LIBS=no
fi''',
    "shared-library fatal block",
)

replace_once(
    configure_ac,
    '''dlopen_api=no
loadlibrary_api=no

case $lt_cv_dlopen in''',
    '''dlopen_api=no
loadlibrary_api=no

if test $SHARED_LIBS = no; then
  lt_cv_dlopen=no
  lt_cv_dlopen_libs=
fi

case $lt_cv_dlopen in''',
    "static dynamic-loader reset",
)

replace_once(
    configure_ac,
    '''  *)
    AC_MSG_ERROR([Octave requires some way to perform dynamic linking.])
  ;;
esac''',
    '''  *)
    if test $SHARED_LIBS = yes; then
      AC_MSG_ERROR([Octave requires some way to perform dynamic linking.])
    else
      DL_API_MSG="disabled (static build)"
    fi
  ;;
esac''',
    "dynamic-loader fatal block",
)

replace_once(
    configure,
    '''else
  SHARED_LIBS=no
  # Note: Octave doesn't build currently without shared libraries.  And it
  #       might not work or make sense at all to build static Octave libraries.
  #       All existing logic for this use-case is still in place in case
  #       someone would like to base on that to build static versions of the
  #       libraries.
  as_fn_error $? "Building shared libraries is required!" "$LINENO" 5
fi''',
    '''else
  SHARED_LIBS=no
fi''',
    "generated shared-library fatal block",
)

replace_once(
    configure,
    '''dlopen_api=no
loadlibrary_api=no

case $lt_cv_dlopen in''',
    '''dlopen_api=no
loadlibrary_api=no

if test $SHARED_LIBS = no; then
  lt_cv_dlopen=no
  lt_cv_dlopen_libs=
fi

case $lt_cv_dlopen in''',
    "generated static dynamic-loader reset",
)

replace_once(
    configure,
    '''  *)
    as_fn_error $? "Octave requires some way to perform dynamic linking." "$LINENO" 5
  ;;
esac''',
    '''  *)
    if test $SHARED_LIBS = yes; then
      as_fn_error $? "Octave requires some way to perform dynamic linking." "$LINENO" 5
    else
      DL_API_MSG="disabled (static build)"
    fi
  ;;
esac''',
    "generated dynamic-loader fatal block",
)

replace_once(
    configure_ac,
    '''LIBOCTINTERP_LINK_DEPS="$FT2_LIBS $HDF5_LIBS $MAGICK_LIBS $Z_LIBS $SPARSE_XLIBS $FFTW_XLIBS $OPENGL_LIBS $FONTCONFIG_LIBS $FREETYPE_LIBS $WAYLAND_CLIENT_LIBS $X11_LIBS $CARBON_LIBS $GL2PS_LIBS $JAVA_LIBS $LAPACK_LIBS"

LIBOCTINTERP_LINK_OPTS="$FT2_LDFLAGS $HDF5_LDFLAGS $MAGICK_LDFLAGS $WAYLAND_CLIENT_LDFLAGS $Z_LDFLAGS $SPARSE_XLDFLAGS $FFTW_XLDFLAGS"''',
    '''LIBOCTINTERP_LINK_DEPS="$FT2_LIBS $HDF5_LIBS $MAGICK_LIBS $Z_LIBS $SPARSE_XLIBS $FFTW_XLIBS $OPENGL_LIBS $FONTCONFIG_LIBS $FREETYPE_LIBS $WAYLAND_CLIENT_LIBS $X11_LIBS $CARBON_LIBS $GL2PS_LIBS $JAVA_LIBS $LAPACK_LIBS"
if test $SHARED_LIBS = no; then
  LIBOCTINTERP_LINK_DEPS="$QHULL_LIBS $LIBOCTINTERP_LINK_DEPS"
fi

LIBOCTINTERP_LINK_OPTS="$FT2_LDFLAGS $HDF5_LDFLAGS $MAGICK_LDFLAGS $WAYLAND_CLIENT_LDFLAGS $Z_LDFLAGS $SPARSE_XLDFLAGS $FFTW_XLDFLAGS"''',
    "static Qhull liboctinterp link dependency",
)

replace_once(
    configure,
    '''LIBOCTINTERP_LINK_DEPS="$FT2_LIBS $HDF5_LIBS $MAGICK_LIBS $Z_LIBS $SPARSE_XLIBS $FFTW_XLIBS $OPENGL_LIBS $FONTCONFIG_LIBS $FREETYPE_LIBS $WAYLAND_CLIENT_LIBS $X11_LIBS $CARBON_LIBS $GL2PS_LIBS $JAVA_LIBS $LAPACK_LIBS"

LIBOCTINTERP_LINK_OPTS="$FT2_LDFLAGS $HDF5_LDFLAGS $MAGICK_LDFLAGS $WAYLAND_CLIENT_LDFLAGS $Z_LDFLAGS $SPARSE_XLDFLAGS $FFTW_XLDFLAGS"''',
    '''LIBOCTINTERP_LINK_DEPS="$FT2_LIBS $HDF5_LIBS $MAGICK_LIBS $Z_LIBS $SPARSE_XLIBS $FFTW_XLIBS $OPENGL_LIBS $FONTCONFIG_LIBS $FREETYPE_LIBS $WAYLAND_CLIENT_LIBS $X11_LIBS $CARBON_LIBS $GL2PS_LIBS $JAVA_LIBS $LAPACK_LIBS"
if test $SHARED_LIBS = no; then
  LIBOCTINTERP_LINK_DEPS="$QHULL_LIBS $LIBOCTINTERP_LINK_DEPS"
fi

LIBOCTINTERP_LINK_OPTS="$FT2_LDFLAGS $HDF5_LDFLAGS $MAGICK_LDFLAGS $WAYLAND_CLIENT_LDFLAGS $Z_LDFLAGS $SPARSE_XLDFLAGS $FFTW_XLDFLAGS"''',
    "generated static Qhull liboctinterp link dependency",
)

replace_once(
    acinclude,
    "#define F77_CHAR_ARG_LEN_DECL , long",
    "#define F77_CHAR_ARG_LEN_DECL , int",
    "ARPACK configure f2c hidden CHARACTER length",
)

replace_once(
    configure,
    "#define F77_CHAR_ARG_LEN_DECL , long",
    "#define F77_CHAR_ARG_LEN_DECL , int",
    "generated ARPACK configure f2c hidden CHARACTER length",
)

replace_once(
    configure_ac,
    '''fi
LIBS="$save_LIBS"

if test $ENABLE_64 = yes; then''',
    '''fi
LIBS="$save_LIBS"

## OCTAVE_CHECK_LIB(qrupdate, ..., [Fortran 77]) restores the configure
## language to C++ only when QRUPDATE_LIBS is non-empty at runtime.  Keep the
## following SuiteSparse probes in the C++ language they were generated for
## even when qrupdate is explicitly disabled.
AC_LANG(C++)

if test $ENABLE_64 = yes; then''',
    "SuiteSparse configure language restoration",
)

replace_once(
    configure,
    '''fi
LIBS="$save_LIBS"

if test $ENABLE_64 = yes; then''',
    '''fi
LIBS="$save_LIBS"

ac_ext=cpp
ac_cpp='$CXXCPP $CPPFLAGS'
ac_compile='$CXX -c $CXXFLAGS $CPPFLAGS conftest.$ac_ext >&5'
ac_link='$CXX -o conftest$ac_exeext $CXXFLAGS $CPPFLAGS $LDFLAGS conftest.$ac_ext $LIBS >&5'
ac_compiler_gnu=$ac_cv_cxx_compiler_gnu

if test $ENABLE_64 = yes; then''',
    "generated SuiteSparse configure language restoration",
)

replace_once(
    configure_ac,
    'SPARSE_XLIBS="$CHOLMOD_LIBS $UMFPACK_LIBS $AMD_LIBS $CAMD_LIBS $COLAMD_LIBS $CCOLAMD_LIBS $CXSPARSE_LIBS $SUITESPARSECONFIG_LIBS $SPQR_LIBS"',
    'SPARSE_XLIBS="$UMFPACK_LIBS $CHOLMOD_LIBS $AMD_LIBS $CAMD_LIBS $COLAMD_LIBS $CCOLAMD_LIBS $CXSPARSE_LIBS $SUITESPARSECONFIG_LIBS $SPQR_LIBS"',
    "SuiteSparse static link order",
)

replace_once(
    configure,
    'SPARSE_XLIBS="$CHOLMOD_LIBS $UMFPACK_LIBS $AMD_LIBS $CAMD_LIBS $COLAMD_LIBS $CCOLAMD_LIBS $CXSPARSE_LIBS $SUITESPARSECONFIG_LIBS $SPQR_LIBS"',
    'SPARSE_XLIBS="$UMFPACK_LIBS $CHOLMOD_LIBS $AMD_LIBS $CAMD_LIBS $COLAMD_LIBS $CCOLAMD_LIBS $CXSPARSE_LIBS $SUITESPARSECONFIG_LIBS $SPQR_LIBS"',
    "generated SuiteSparse static link order",
)
PY

if [[ "$octave_source_dir/configure.ac" -nt "$octave_source_dir/aclocal.m4" ]]; then
  echo "Octave configure.ac rewrite unexpectedly made aclocal.m4 stale" >&2
  exit 1
fi
if [[ "$octave_source_dir/aclocal.m4" -nt "$octave_source_dir/configure" ]]; then
  echo "Octave configure rewrite unexpectedly made generated configure stale" >&2
  exit 1
fi
printf 'OCTAVE_CORE_STAGE=autotools-release-mtimes pass\n'

python3 - "$octave_source_dir/libinterp/module.mk" \
    "$octave_source_dir/libinterp/dldfcn/module.mk" \
    "$octave_source_dir/Makefile.in" \
    "$octave_source_dir/libinterp/mk-builtins.pl" \
    "$octave_source_dir/libinterp/corefcn/defun-dld.h" <<'PY'
import os
from pathlib import Path
import sys


def replace_once(path, old, new, description, preserve_mtime=False):
    original_stat = path.stat()
    text = path.read_text(encoding="utf-8")
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"{path}: expected one {description}, found {count}")
    path.write_text(text.replace(old, new), encoding="utf-8")
    if preserve_mtime:
        os.utime(path, ns=(original_stat.st_atime_ns, original_stat.st_mtime_ns))


module_path = Path(sys.argv[1])
dld_module_path = Path(sys.argv[2])
makefile_in_path = Path(sys.argv[3])
mk_builtins_path = Path(sys.argv[4])
defun_dld_path = Path(sys.argv[5])

replace_once(
    module_path,
    '''DLD_LIBOCTINTERP_LIBADD = $(OCT_LTLINK_DEPS)
LIBINTERP_DLDFCN_LIBADD =''',
    '''STATIC_DLDFCN_BUILTINS = gzip convhulln __delaunayn__
STATIC_DLDFCN_OBJECTS = $(if $(filter no,$(SHARED_LIBS)),%reldir%/dldfcn/gzip_la-gzip.lo %reldir%/dldfcn/convhulln_la-convhulln.lo %reldir%/dldfcn/__delaunayn___la-__delaunayn__.lo,)

DLD_LIBOCTINTERP_LIBADD = $(OCT_LTLINK_DEPS)
LIBINTERP_DLDFCN_LIBADD = $(STATIC_DLDFCN_OBJECTS) $(if $(filter no,$(SHARED_LIBS)),$(QHULL_LIBS),)
EXTRA_%canon_reldir%_liboctinterp_la_DEPENDENCIES = $(STATIC_DLDFCN_OBJECTS)''',
    "static DLD liboctinterp integration block",
    preserve_mtime=True,
)

replace_once(
    module_path,
    '''mkbuiltins_dld_opt =''',
    '''mkbuiltins_dld_opt = $(if $(filter no,$(SHARED_LIBS)),$(addprefix --dld-function=,$(STATIC_DLDFCN_BUILTINS)),)''',
    "static DLD built-in generator options",
    preserve_mtime=True,
)

replace_once(
    dld_module_path,
    '''%canon_reldir%_gzip_la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(Z_CPPFLAGS) $(BZ2_CPPFLAGS)''',
    '''%canon_reldir%_gzip_la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(Z_CPPFLAGS) $(BZ2_CPPFLAGS) $(if $(filter no,$(SHARED_LIBS)),-DOCTAVE_STATIC_DLD_BUILTINS,)''',
    "static gzip DLD compile mode",
    preserve_mtime=True,
)

replace_once(
    dld_module_path,
    '''%canon_reldir%___delaunayn___la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(QHULL_CPPFLAGS)''',
    '''%canon_reldir%___delaunayn___la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(QHULL_CPPFLAGS) $(if $(filter no,$(SHARED_LIBS)),-DOCTAVE_STATIC_DLD_BUILTINS,)''',
    "static __delaunayn__ DLD compile mode",
    preserve_mtime=True,
)

replace_once(
    dld_module_path,
    '''%canon_reldir%_convhulln_la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(QHULL_CPPFLAGS)''',
    '''%canon_reldir%_convhulln_la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(QHULL_CPPFLAGS) $(if $(filter no,$(SHARED_LIBS)),-DOCTAVE_STATIC_DLD_BUILTINS,)''',
    "static convhulln DLD compile mode",
    preserve_mtime=True,
)

replace_once(
    makefile_in_path,
    '''libinterp_dldfcn_gzip_la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(Z_CPPFLAGS) $(BZ2_CPPFLAGS)''',
    '''libinterp_dldfcn_gzip_la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(Z_CPPFLAGS) $(BZ2_CPPFLAGS) $(if $(filter no,$(SHARED_LIBS)),-DOCTAVE_STATIC_DLD_BUILTINS,)''',
    "generated static gzip DLD compile mode",
    preserve_mtime=True,
)

replace_once(
    makefile_in_path,
    '''libinterp_dldfcn___delaunayn___la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(QHULL_CPPFLAGS)''',
    '''libinterp_dldfcn___delaunayn___la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(QHULL_CPPFLAGS) $(if $(filter no,$(SHARED_LIBS)),-DOCTAVE_STATIC_DLD_BUILTINS,)''',
    "generated static __delaunayn__ DLD compile mode",
    preserve_mtime=True,
)

replace_once(
    makefile_in_path,
    '''libinterp_dldfcn_convhulln_la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(QHULL_CPPFLAGS)''',
    '''libinterp_dldfcn_convhulln_la_CPPFLAGS = $(libinterp_liboctinterp_la_CPPFLAGS) $(QHULL_CPPFLAGS) $(if $(filter no,$(SHARED_LIBS)),-DOCTAVE_STATIC_DLD_BUILTINS,)''',
    "generated static convhulln DLD compile mode",
    preserve_mtime=True,
)

replace_once(
    makefile_in_path,
    '''DLD_LIBOCTINTERP_LIBADD = $(OCT_LTLINK_DEPS)
LIBINTERP_DLDFCN_LIBADD = ''',
    '''DLD_LIBOCTINTERP_LIBADD = $(OCT_LTLINK_DEPS)
LIBINTERP_DLDFCN_LIBADD =\x20
STATIC_DLDFCN_BUILTINS = gzip convhulln __delaunayn__
STATIC_DLDFCN_OBJECTS = $(if $(filter no,$(SHARED_LIBS)),libinterp/dldfcn/gzip_la-gzip.lo libinterp/dldfcn/convhulln_la-convhulln.lo libinterp/dldfcn/__delaunayn___la-__delaunayn__.lo,)
LIBINTERP_DLDFCN_LIBADD = $(STATIC_DLDFCN_OBJECTS) $(if $(filter no,$(SHARED_LIBS)),$(QHULL_LIBS),)
EXTRA_libinterp_liboctinterp_la_DEPENDENCIES = $(STATIC_DLDFCN_OBJECTS)''',
    "generated static DLD liboctinterp integration block",
    preserve_mtime=True,
)

replace_once(
    makefile_in_path,
    '''mkbuiltins_dld_opt = ''',
    '''mkbuiltins_dld_opt =\x20
mkbuiltins_dld_opt = $(if $(filter no,$(SHARED_LIBS)),$(addprefix --dld-function=,$(STATIC_DLDFCN_BUILTINS)),)''',
    "generated static DLD built-in generator options",
    preserve_mtime=True,
)

replace_once(
    mk_builtins_path,
    '''$make_header = 0;
$make_source = 0;

$have_options = 1;''',
    '''$make_header = 0;
$make_source = 0;
%dld_functions = ();

$have_options = 1;''',
    "DLD selection state in built-in generator",
)

replace_once(
    mk_builtins_path,
    '''  elsif ($opt eq "--source")
    {
      die "mk-builtins.pl: only one of --header or --source may be specified" if ($make_header);

      $make_source = 1;
    }
  else
    {''',
    '''  elsif ($opt eq "--source")
    {
      die "mk-builtins.pl: only one of --header or --source may be specified" if ($make_header);

      $make_source = 1;
    }
  elsif ($opt =~ /^--dld-function=(.+)$/)
    {
      $dld_functions{$1} = 1;
    }
  else
    {''',
    "DLD selection option in built-in generator",
)

replace_once(
    mk_builtins_path,
    '''die "usage: mk-builtins.pl --header|--source SRCDIR -- f1 f2 ..." if (! @ARGV);''',
    '''die "usage: mk-builtins.pl --header|--source [--dld-function=NAME ...] SRCDIR -- f1 f2 ..." if (! @ARGV);''',
    "built-in generator usage text",
)

replace_once(
    mk_builtins_path,
    '''      if (/^[ \\t]*DEF(METHOD|UN)[ \\t]*\\( *([^ ,]*).*$/)
      {
        $name = "F$2";
        $is_method = ($1 eq "METHOD");
      }
      elsif (/^[ \\t]*DEF(METHOD|UN)X[ \\t]*\\( *"[^"]*" *, *([^ ,]*).*$/)
      {
        $name = $2;
        $is_method = ($1 eq "METHOD");
      }''',
    '''      if (/^[ \\t]*DEF(METHOD|UN)_DLD[ \\t]*\\( *([^ ,]*).*$/)
      {
        $name = "F$2" if (exists ($dld_functions{$2}));
        $is_method = ($1 eq "METHOD");
      }
      elsif (/^[ \\t]*DEF(METHOD|UN)X_DLD[ \\t]*\\( *"([^"]*)" *, *([^ ,]*).*$/)
      {
        $name = $3 if (exists ($dld_functions{$2}));
        $is_method = ($1 eq "METHOD");
      }
      elsif (/^[ \\t]*DEF(METHOD|UN)[ \\t]*\\( *([^ ,]*).*$/)
      {
        $name = "F$2";
        $is_method = ($1 eq "METHOD");
      }
      elsif (/^[ \\t]*DEF(METHOD|UN)X[ \\t]*\\( *"[^"]*" *, *([^ ,]*).*$/)
      {
        $name = $2;
        $is_method = ($1 eq "METHOD");
      }''',
    "DLD declarations in built-in generator",
)

replace_once(
    mk_builtins_path,
    '''      if ($line =~ /^ *DEF(METHOD|UN) *\\( *([^ ,]*) *,.*$/)
      {
        $type = "fun";
        $fname = "F$2";
        $name = "$2";
      }
      elsif ($line =~ /^ *DEF(METHOD|UN)X *\\( *"([^"]*)" *, *([^ ,]*) *,.*$/)
      {
        $type = "fun";
        $fname = "$3";
        $name = "$2";
      }''',
    '''      if ($line =~ /^ *DEF(METHOD|UN)_DLD *\\( *([^ ,]*) *,.*$/)
      {
        if (exists ($dld_functions{$2}))
          {
            $type = "fun";
            $fname = "F$2";
            $name = "$2";
          }
      }
      elsif ($line =~ /^ *DEF(METHOD|UN)X_DLD *\\( *"([^"]*)" *, *([^ ,]*) *,.*$/)
      {
        if (exists ($dld_functions{$2}))
          {
            $type = "fun";
            $fname = "$3";
            $name = "$2";
          }
      }
      elsif ($line =~ /^ *DEF(METHOD|UN) *\\( *([^ ,]*) *,.*$/)
      {
        $type = "fun";
        $fname = "F$2";
        $name = "$2";
      }
      elsif ($line =~ /^ *DEF(METHOD|UN)X *\\( *"([^"]*)" *, *([^ ,]*) *,.*$/)
      {
        $type = "fun";
        $fname = "$3";
        $name = "$2";
      }''',
    "DLD installers in built-in generator",
)

replace_once(
    defun_dld_path,
    '''#if defined (OCTAVE_USE_STATIC_DEFUN)''',
    '''#if defined (OCTAVE_USE_STATIC_DEFUN) && ! defined (OCTAVE_STATIC_DLD_BUILTINS)''',
    "selective static DLD visibility guard",
)
PY

if [[ "$octave_source_dir/libinterp/module.mk" -nt "$octave_source_dir/Makefile.in" \
    || "$octave_source_dir/libinterp/dldfcn/module.mk" -nt "$octave_source_dir/Makefile.in" ]]; then
  echo "Octave static DLD rewrites unexpectedly made Makefile.in stale" >&2
  exit 1
fi
printf 'OCTAVE_CORE_STAGE=static-dld-source-rewrite pass builtins=gzip,convhulln,__delaunayn__\n'

python3 - "$octave_source_dir/liboctave/util/f77-fcn.h" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
old = '''#elif defined (F77_USES_F2C_CALLING_CONVENTION)

/* Assume f2c-compatible calling convention.  */

/* Use these macros to pass character strings from C to Fortran.  f2c
   appends all length arguments at the end of the parameter list.  */

#define F77_CHAR_ARG(x) x
#define F77_CONST_CHAR_ARG(x) F77_CHAR_ARG (x)
#define F77_CHAR_ARG2(x, l) x
#define F77_CONST_CHAR_ARG2(x, l) F77_CHAR_ARG2 (x, l)
#define F77_CXX_STRING_ARG(x) F77_CONST_CHAR_ARG2 (x.c_str (), x.length ())
#define F77_CHAR_ARG_LEN(l) , l
#define F77_CHAR_ARG_LEN_TYPE long'''
new = old.replace("#define F77_CHAR_ARG_LEN_TYPE long",
                  "#define F77_CHAR_ARG_LEN_TYPE int")
count = text.count(old)
if count != 1:
    raise SystemExit(f"expected one Octave f2c character-length block, found {count}")
path.write_text(text.replace(old, new), encoding="utf-8")
PY

python3 - "$octave_source_dir/liboctave/numeric/oct-convn.h" \
    "$octave_source_dir/liboctave/numeric/oct-specfun.h" <<'PY'
from pathlib import Path
import sys

convn_path = Path(sys.argv[1])
specfun_path = Path(sys.argv[2])

convn_text = convn_path.read_text(encoding="utf-8")
old_convn = "convn_type convert_enum (::convn_type ct)"
new_convn = "inline convn_type convert_enum (::convn_type ct)"
if convn_text.count(old_convn) != 1:
    raise SystemExit("expected one oct-convn convert_enum definition")
convn_path.write_text(convn_text.replace(old_convn, new_convn), encoding="utf-8")

specfun_text = specfun_path.read_text(encoding="utf-8")
old_erfc = "inline float erfc (float x) { return std::erfcf (x); }"
new_erfc = "inline float erfc (float x) { return static_cast<float> (std::erfc (static_cast<double> (x))); }"
if specfun_text.count(old_erfc) != 1:
    raise SystemExit("expected one float erfc wrapper")
specfun_path.write_text(specfun_text.replace(old_erfc, new_erfc), encoding="utf-8")
PY

python3 - "$octave_source_dir/libgnu/getlocalename_l-unsafe.c" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")

old_include = '''#if (__GLIBC__ >= 2 && !defined __UCLIBC__) || (defined __linux__ && HAVE_LANGINFO_H) || defined __CYGWIN__
# include <langinfo.h>
#endif'''
new_include = '''#if (__GLIBC__ >= 2 && !defined __UCLIBC__) || (defined __linux__ && HAVE_LANGINFO_H) || defined __CYGWIN__ || (defined __COSMOPOLITAN__ && HAVE_LANGINFO_H)
# include <langinfo.h>
#endif'''
if text.count(old_include) != 1:
    raise SystemExit("expected one gnulib langinfo include condition")
text = text.replace(old_include, new_include)

old_branch = '''#elif defined __linux__ && HAVE_LANGINFO_H && defined NL_LOCALE_NAME
      /* musl libc */
      const char *name = nl_langinfo_l (NL_LOCALE_NAME (category), locale);'''
new_branch = '''#elif (defined __linux__ || defined __COSMOPOLITAN__) && HAVE_LANGINFO_H && defined NL_LOCALE_NAME
      /* musl libc or Cosmopolitan Libc */
      const char *name = nl_langinfo_l (NL_LOCALE_NAME (category), locale);'''
if text.count(old_branch) != 1:
    raise SystemExit("expected one gnulib NL_LOCALE_NAME branch")
text = text.replace(old_branch, new_branch)

path.write_text(text, encoding="utf-8")
PY

python3 - "$octave_source_dir/liboctave/wrappers/cxx-signal-helpers.cc" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")

old_includes = '''#include <sys/types.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>'''
new_includes = '''#include <sys/types.h>
#include <errno.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>'''
if text.count(old_includes) != 1:
    raise SystemExit("expected one Octave signal-helper include block")
text = text.replace(old_includes, new_includes)

old_wait = '''      if (sigwait (&async_signals, &sig_caught))
        {
          // FIXME: what else should we do?
          abort ();
        }'''
new_wait = '''      int status = sigwait (&async_signals, &sig_caught);

      if (status)
        {
#if defined (__COSMOPOLITAN__)
          if (status == EINTR || (status == -1 && errno == EINTR))
            continue;

          if (status == ENOSYS || (status == -1 && errno == ENOSYS))
            {
              while (1)
                pause ();
            }
#endif

          // FIXME: what else should we do?
          abort ();
        }'''
if text.count(old_wait) != 1:
    raise SystemExit("expected one Octave signal-watcher sigwait block")
text = text.replace(old_wait, new_wait)

path.write_text(text, encoding="utf-8")
PY

python3 - "$octave_source_dir/libinterp/corefcn/interpreter.cc" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")

old_decl = '''std::atomic<bool> octave_initialized{false};

OCTAVE_BEGIN_NAMESPACE(octave)'''
new_decl = '''std::atomic<bool> octave_initialized{false};

#if ! defined (HAVE_DLOPEN_API) && ! defined (HAVE_LOADLIBRARY_API)
extern "C" void octave_set_xerbla_handler (void (*) (void));
#endif

OCTAVE_BEGIN_NAMESPACE(octave)'''
if text.count(old_decl) != 1:
    raise SystemExit("expected one Octave interpreter namespace prologue")
text = text.replace(old_decl, new_decl)

old_handler = '''  typedef void (*xerbla_handler_ptr) ();

  typedef void (*octave_set_xerbla_handler_ptr) (xerbla_handler_ptr);

  dynamic_library libs ("");

  if (libs)
    {
      octave_set_xerbla_handler_ptr octave_set_xerbla_handler
        = reinterpret_cast<octave_set_xerbla_handler_ptr>
          (libs.search ("octave_set_xerbla_handler"));

      if (octave_set_xerbla_handler)
        octave_set_xerbla_handler (xerbla_abort);
    }'''
new_handler = '''#if defined (HAVE_DLOPEN_API) || defined (HAVE_LOADLIBRARY_API)
  typedef void (*xerbla_handler_ptr) ();

  typedef void (*octave_set_xerbla_handler_ptr) (xerbla_handler_ptr);

  dynamic_library libs ("");

  if (libs)
    {
      octave_set_xerbla_handler_ptr octave_set_xerbla_handler
        = reinterpret_cast<octave_set_xerbla_handler_ptr>
          (libs.search ("octave_set_xerbla_handler"));

      if (octave_set_xerbla_handler)
        octave_set_xerbla_handler (xerbla_abort);
    }
#else
  octave_set_xerbla_handler (xerbla_abort);
#endif'''
if text.count(old_handler) != 1:
    raise SystemExit("expected one Octave xerbla dynamic lookup block")
text = text.replace(old_handler, new_handler)

path.write_text(text, encoding="utf-8")
PY

python3 - "$octave_source_dir/libinterp/corefcn/oct-procbuf.cc" \
    "$octave_source_dir/liboctave/system/oct-sysdep.cc" \
    "$octave_source_dir/libinterp/corefcn/toplev.cc" \
    "$octave_source_dir/liboctave/wrappers/octave-popen2.c" <<'PY'
from pathlib import Path
import sys


def replace_once(path, old, new, description):
    text = path.read_text(encoding="utf-8")
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"{path}: expected one {description}, found {count}")
    path.write_text(text.replace(old, new), encoding="utf-8")


procbuf_path = Path(sys.argv[1])
sysdep_path = Path(sys.argv[2])
toplev_path = Path(sys.argv[3])
popen2_path = Path(sys.argv[4])

replace_once(
    procbuf_path,
    '''#include <cerrno>
#include <cstdlib>

#include <iomanip>''',
    '''#include <cerrno>
#include <cstdlib>
#include <cstring>

#include <iomanip>
#include <string>
#include <vector>

#if defined (__COSMOPOLITAN__)
#  include <spawn.h>
#  include <sys/utsname.h>
#endif''',
    "Octave procbuf include block",
)

replace_once(
    procbuf_path,
    '''#if ! defined (BUFSIZ)
#  define BUFSIZ 1024
#endif

procbuf *
procbuf::open (const char *command, int mode)''',
    '''#if ! defined (BUFSIZ)
#  define BUFSIZ 1024
#endif

#if defined (__COSMOPOLITAN__)

static bool
cosmopolitan_running_on_windows ()
{
  struct utsname info;

  return (::uname (&info) == 0 && std::strcmp (info.sysname, "Windows") == 0);
}

static bool
cosmopolitan_command_path_boundary (char ch)
{
  return ch == '"' || ch == 39 || ch == ' ' || ch == '\t'
         || ch == '=' || ch == '(' || ch == '[' || ch == '{'
         || ch == ';' || ch == ',' || ch == '&' || ch == '|'
         || ch == '<' || ch == '>';
}

static std::string
cosmopolitan_windows_command (const std::string& command)
{
  std::string result;
  result.reserve (command.size () + 4);

  for (std::size_t i = 0; i < command.size (); )
    {
      bool at_boundary
        = (i == 0 || cosmopolitan_command_path_boundary (command[i-1]));

      if (at_boundary && i + 2 < command.size ()
          && command[i] == '/'
          && command[i+1] >= 'A' && command[i+1] <= 'Z'
          && command[i+2] == '/')
        {
          result.push_back (command[i+1]);
          result.push_back (':');
          result.push_back ('/');
          i += 3;
        }
      else
        result.push_back (command[i++]);
    }

  return result;
}

static std::vector<char *>
cosmopolitan_command_environment (const char *command,
                                  std::vector<std::string>& storage)
{
  static const std::string command_prefix = "OCTAVE_COSMO_COMMAND=";

  for (char **entry = environ; entry && *entry; entry++)
    {
      std::string value (*entry);

      if (value.compare (0, command_prefix.size (), command_prefix) != 0)
        storage.push_back (value);
    }

  storage.push_back (command_prefix
                     + cosmopolitan_windows_command (std::string (command)));

  std::vector<char *> environment;
  environment.reserve (storage.size () + 1);

  for (std::string& value : storage)
    environment.push_back (const_cast<char *> (value.c_str ()));

  environment.push_back (nullptr);
  return environment;
}

#endif

procbuf *
procbuf::open (const char *command, int mode)''',
    "Cosmopolitan procbuf helper insertion point",
)

replace_once(
    procbuf_path,
    '''  m_proc_pid = ::fork ();

  if (m_proc_pid == 0)''',
    '''#if defined (__COSMOPOLITAN__)
  if (cosmopolitan_running_on_windows ())
    {
      posix_spawn_file_actions_t actions;
      posix_spawnattr_t attr;
      bool actions_initialized = false;
      bool attr_initialized = false;

      int spawn_error = ::posix_spawn_file_actions_init (&actions);

      if (spawn_error == 0)
        actions_initialized = true;

      if (spawn_error == 0)
        {
          spawn_error = ::posix_spawnattr_init (&attr);
          if (spawn_error == 0)
            attr_initialized = true;
        }

      if (spawn_error == 0)
        spawn_error = ::posix_spawnattr_setflags (&attr, POSIX_SPAWN_USEVFORK);

      if (spawn_error == 0)
        spawn_error = ::posix_spawn_file_actions_addclose (&actions, parent_end);

      if (spawn_error == 0 && child_end != child_std_end)
        {
          spawn_error
            = ::posix_spawn_file_actions_adddup2 (&actions, child_end,
                                                  child_std_end);

          if (spawn_error == 0)
            spawn_error = ::posix_spawn_file_actions_addclose (&actions,
                                                               child_end);
        }

      if (spawn_error == 0)
        {
          for (procbuf *buf = procbuf_list; buf; buf = buf->m_next)
            {
              FILE *fp = buf->m_f;

              if (fp)
                {
                  int fd = ::fileno (fp);

                  if (fd >= 0 && fd != child_std_end
                      && fd != parent_end && fd != child_end)
                    {
                      spawn_error
                        = ::posix_spawn_file_actions_addclose (&actions, fd);

                      if (spawn_error != 0)
                        break;
                    }
                }
            }
        }

      std::vector<std::string> environment_storage;
      std::vector<char *> environment;

      if (spawn_error == 0)
        environment = cosmopolitan_command_environment (command,
                                                        environment_storage);

      char *const spawn_argv[] = {
        const_cast<char *> ("cmd.exe"),
        const_cast<char *> ("/d"),
        const_cast<char *> ("/s"),
        const_cast<char *> ("/c"),
        const_cast<char *> ("call"),
        const_cast<char *> ("%OCTAVE_COSMO_COMMAND%"),
        nullptr
      };

      if (spawn_error == 0)
        spawn_error = ::posix_spawnp (&m_proc_pid, spawn_argv[0], &actions,
                                      &attr, spawn_argv, environment.data ());

      if (attr_initialized)
        ::posix_spawnattr_destroy (&attr);
      if (actions_initialized)
        ::posix_spawn_file_actions_destroy (&actions);

      octave_close_wrapper (child_end);

      if (spawn_error != 0)
        {
          octave_close_wrapper (parent_end);
          errno = spawn_error;
          return nullptr;
        }

      m_f = (::fdopen (parent_end, (mode & std::ios::in) ? "r" : "w"));

      if (! m_f)
        {
          int saved_errno = errno;
          octave_close_wrapper (parent_end);

          int ignored_status;
          pid_t wait_pid;
          do
            {
              wait_pid = octave::sys::waitpid (m_proc_pid, &ignored_status, 0);
            }
          while (wait_pid == -1 && errno == EINTR);

          errno = saved_errno;
          return nullptr;
        }

      if (mode & std::ios::out)
        ::setvbuf (m_f, nullptr, _IOLBF, BUFSIZ);

      m_open_p = true;

      m_next = procbuf_list;
      procbuf_list = this;

      return this;
    }
#endif

  m_proc_pid = ::fork ();

  if (m_proc_pid == 0)''',
    "Cosmopolitan procbuf spawn path",
)

replace_once(
    sysdep_path,
    '''#include <cstdlib>
#include <locale>
#include <codecvt>''',
    '''#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <locale>
#include <codecvt>
#include <string>
#include <vector>

#if defined (__COSMOPOLITAN__)
#  include <spawn.h>
#  include <sys/utsname.h>
#  include <sys/wait.h>
#  include <unistd.h>
#endif''',
    "Octave sysdep include block",
)

replace_once(
    sysdep_path,
    '''OCTAVE_BEGIN_NAMESPACE(octave)
OCTAVE_BEGIN_NAMESPACE(sys)

int
system (const std::string& cmd_str)''',
    '''OCTAVE_BEGIN_NAMESPACE(octave)
OCTAVE_BEGIN_NAMESPACE(sys)

#if defined (__COSMOPOLITAN__)

static bool
cosmopolitan_running_on_windows ()
{
  struct utsname info;

  return (::uname (&info) == 0 && std::strcmp (info.sysname, "Windows") == 0);
}

static bool
cosmopolitan_command_path_boundary (char ch)
{
  return ch == '"' || ch == 39 || ch == ' ' || ch == '\t'
         || ch == '=' || ch == '(' || ch == '[' || ch == '{'
         || ch == ';' || ch == ',' || ch == '&' || ch == '|'
         || ch == '<' || ch == '>';
}

static std::string
cosmopolitan_windows_command (const std::string& command)
{
  std::string result;
  result.reserve (command.size () + 4);

  for (std::size_t i = 0; i < command.size (); )
    {
      bool at_boundary
        = (i == 0 || cosmopolitan_command_path_boundary (command[i-1]));

      if (at_boundary && i + 2 < command.size ()
          && command[i] == '/'
          && command[i+1] >= 'A' && command[i+1] <= 'Z'
          && command[i+2] == '/')
        {
          result.push_back (command[i+1]);
          result.push_back (':');
          result.push_back ('/');
          i += 3;
        }
      else
        result.push_back (command[i++]);
    }

  return result;
}

static std::vector<char *>
cosmopolitan_command_environment (const std::string& command,
                                  std::vector<std::string>& storage)
{
  static const std::string command_prefix = "OCTAVE_COSMO_COMMAND=";

  for (char **entry = environ; entry && *entry; entry++)
    {
      std::string value (*entry);

      if (value.compare (0, command_prefix.size (), command_prefix) != 0)
        storage.push_back (value);
    }

  storage.push_back (command_prefix + cosmopolitan_windows_command (command));

  std::vector<char *> environment;
  environment.reserve (storage.size () + 1);

  for (std::string& value : storage)
    environment.push_back (const_cast<char *> (value.c_str ()));

  environment.push_back (nullptr);
  return environment;
}

#endif

int
system (const std::string& cmd_str)''',
    "Cosmopolitan sysdep helper insertion point",
)

replace_once(
    sysdep_path,
    '''system (const std::string& cmd_str)
{
#if defined (OCTAVE_USE_WINDOWS_API)''',
    '''system (const std::string& cmd_str)
{
#if defined (__COSMOPOLITAN__)
  if (cosmopolitan_running_on_windows ())
    {
      posix_spawnattr_t attr;
      int spawn_error = ::posix_spawnattr_init (&attr);

      if (spawn_error != 0)
        {
          errno = spawn_error;
          return -1;
        }

      spawn_error = ::posix_spawnattr_setflags (&attr, POSIX_SPAWN_USEVFORK);

      std::vector<std::string> environment_storage;
      std::vector<char *> environment;

      if (spawn_error == 0)
        environment = cosmopolitan_command_environment (cmd_str,
                                                        environment_storage);

      char *const spawn_argv[] = {
        const_cast<char *> ("cmd.exe"),
        const_cast<char *> ("/d"),
        const_cast<char *> ("/s"),
        const_cast<char *> ("/c"),
        const_cast<char *> ("call"),
        const_cast<char *> ("%OCTAVE_COSMO_COMMAND%"),
        nullptr
      };

      pid_t pid = -1;

      if (spawn_error == 0)
        spawn_error = ::posix_spawnp (&pid, spawn_argv[0], nullptr, &attr,
                                      spawn_argv, environment.data ());

      ::posix_spawnattr_destroy (&attr);

      if (spawn_error != 0)
        {
          errno = spawn_error;
          return -1;
        }

      int status = -1;
      pid_t wait_pid;

      do
        {
          wait_pid = ::waitpid (pid, &status, 0);
        }
      while (wait_pid == -1 && errno == EINTR);

      if (wait_pid == -1)
        return -1;

      return status;
    }
#endif

#if defined (OCTAVE_USE_WINDOWS_API)''',
    "Cosmopolitan sysdep system path",
)

replace_once(
    popen2_path,
    '''#  include <sys/types.h>
#  include <sys/wait.h>
#  include <unistd.h>''',
    '''#  include <sys/types.h>
#  include <sys/wait.h>
#  include <unistd.h>

#  if defined (__COSMOPOLITAN__)
#    include <spawn.h>
#    include <sys/socket.h>
#    include <sys/utsname.h>

extern char **environ;
#  endif''',
    "Cosmopolitan popen2 include block",
)

replace_once(
    popen2_path,
    '''// Magic value used to indicate child failed back to parent process
#define OCTAVE_CHILD_FAILURE 129''',
    '''#if defined (__COSMOPOLITAN__)

static bool
cosmopolitan_running_on_windows (void)
{
  struct utsname info;

  return (uname (&info) == 0 && strcmp (info.sysname, "Windows") == 0);
}

#endif

// Magic value used to indicate child failed back to parent process
#define OCTAVE_CHILD_FAILURE 129''',
    "Cosmopolitan popen2 host helper insertion point",
)

replace_once(
    popen2_path,
    '''  if (pipe (child_stdin) < 0)
    {
      *errmsg = strerror (errno);
      return -1;
    }

  if (pipe (child_stdout) < 0)
    {
      close (child_stdin[0]);
      close (child_stdin[1]);

      *errmsg = strerror (errno);
      return -1;
    }''',
    '''#if defined (__COSMOPOLITAN__)
  if (socketpair (AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, child_stdin) < 0)
    {
      *errmsg = strerror (errno);
      return -1;
    }

  if (socketpair (AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, child_stdout) < 0)
    {
      close (child_stdin[0]);
      close (child_stdin[1]);

      *errmsg = strerror (errno);
      return -1;
    }
#else
  if (pipe (child_stdin) < 0)
    {
      *errmsg = strerror (errno);
      return -1;
    }

  if (pipe (child_stdout) < 0)
    {
      close (child_stdin[0]);
      close (child_stdin[1]);

      *errmsg = strerror (errno);
      return -1;
    }
#endif''',
    "Cosmopolitan popen2 socketpair channels",
)

replace_once(
    popen2_path,
    '''  pid = fork ();

  if (pid == 0)''',
    '''#if defined (__COSMOPOLITAN__)
  {
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    bool actions_initialized = false;
    bool attr_initialized = false;
    char *windows_cmd = NULL;
    const char *spawn_cmd = cmd;

    int spawn_error = posix_spawn_file_actions_init (&actions);

    if (spawn_error == 0)
      actions_initialized = true;

    if (spawn_error == 0)
      {
        spawn_error = posix_spawnattr_init (&attr);
        if (spawn_error == 0)
          attr_initialized = true;
      }

    if (spawn_error == 0)
      spawn_error = posix_spawnattr_setflags (&attr, POSIX_SPAWN_USEVFORK);

    if (spawn_error == 0 && child_stdin[0] != STDIN_FILENO)
      spawn_error = posix_spawn_file_actions_adddup2 (&actions,
                                                      child_stdin[0],
                                                      STDIN_FILENO);

    if (spawn_error == 0 && child_stdout[1] != STDOUT_FILENO)
      spawn_error = posix_spawn_file_actions_adddup2 (&actions,
                                                      child_stdout[1],
                                                      STDOUT_FILENO);

    if (spawn_error == 0 && cosmopolitan_running_on_windows ()
        && cmd[0] == '/'
        && ((cmd[1] >= 'A' && cmd[1] <= 'Z')
            || (cmd[1] >= 'a' && cmd[1] <= 'z'))
        && cmd[2] == '/')
      {
        windows_cmd = strdup (cmd);
        if (! windows_cmd)
          spawn_error = ENOMEM;
        else
          {
            windows_cmd[0] = windows_cmd[1];
            windows_cmd[1] = ':';
            spawn_cmd = windows_cmd;
          }
      }

    if (spawn_error == 0)
      spawn_error = posix_spawnp (&pid, spawn_cmd, &actions, &attr,
                                  args, environ);

    free (windows_cmd);

    if (attr_initialized)
      posix_spawnattr_destroy (&attr);
    if (actions_initialized)
      posix_spawn_file_actions_destroy (&actions);

    if (spawn_error != 0)
      {
        close (child_stdin[0]);
        close (child_stdin[1]);
        close (child_stdout[0]);
        close (child_stdout[1]);
        errno = spawn_error;
        *errmsg = strerror (errno);
        return -1;
      }
  }
#else
  pid = fork ();
#endif

  if (pid == 0)''',
    "Cosmopolitan popen2 spawn path",
)

replace_once(
    toplev_path,
    '''#include <cerrno>
#include <cstdlib>

#include <new>''',
    '''#include <cerrno>
#include <cstdlib>
#include <cstring>

#include <new>

#if defined (__COSMOPOLITAN__)
#  include <sys/utsname.h>
#endif''',
    "Octave toplev include block",
)

replace_once(
    toplev_path,
    '''#define STRINGIFY(s) STRINGIFY1(s)
#define STRINGIFY1(s) #s

DEFUN (warranty, , ,''',
    '''#define STRINGIFY(s) STRINGIFY1(s)
#define STRINGIFY1(s) #s

#if defined (__COSMOPOLITAN__)

static bool
cosmopolitan_running_on_windows ()
{
  struct utsname info;

  return (::uname (&info) == 0 && std::strcmp (info.sysname, "Windows") == 0);
}

#endif

DEFUN (warranty, , ,''',
    "Cosmopolitan toplev helper insertion point",
)

replace_once(
    toplev_path,
    '''  if (sys::wifexited (cmd_status))
    cmd_status = sys::wexitstatus (cmd_status);
  else
    cmd_status = 127;''',
    '''#if defined (__COSMOPOLITAN__)
  if (! cosmopolitan_running_on_windows ())
    {
#endif
      if (sys::wifexited (cmd_status))
        cmd_status = sys::wexitstatus (cmd_status);
      else
        cmd_status = 127;
#if defined (__COSMOPOLITAN__)
    }
#endif''',
    "Cosmopolitan captured system status decoding",
)

replace_once(
    toplev_path,
    '''      // The value in status is as returned by waitpid.  If
      // the process exited normally, extract the actual exit
      // status of the command.  Otherwise, return 127 as a
      // failure code.

      if (sys::wifexited (status))
        status = sys::wexitstatus (status);

      retval(0) = status;''',
    '''      // On POSIX hosts the value in status is encoded as returned by
      // waitpid.  Cosmopolitan's Windows process path already reports the
      // native command exit code, so leave it undecoded on that host.

#if defined (__COSMOPOLITAN__)
      if (! cosmopolitan_running_on_windows ())
        {
#endif
          if (sys::wifexited (status))
            status = sys::wexitstatus (status);
#if defined (__COSMOPOLITAN__)
        }
#endif

      retval(0) = status;''',
    "Cosmopolitan direct system status decoding",
)
PY

export PATH="$f2c_root/host-bin:$PATH"
export CC="$compiler"
export CXX="$cxx_compiler"
export F77="$fort77_wrapper"
export FLIBS="$libf2c -lm"
export CPATH="$libf2c_include:$suitesparse_include:$zlib_prefix/include:$fftw_prefix/include:$hdf5_prefix/include:$qhull_source_dir/src:$openssl_prefix/include:$curl_prefix/include:$pcre_prefix/include:$rapidjson_source_dir/include:$fast_float_source_dir/include${CPATH:+:$CPATH}"
export LIBRARY_PATH="$f2c_root/target/lib:$suitesparse_lib:$zlib_prefix/lib:$fftw_prefix/lib:$hdf5_prefix/lib:$qhull_build_dir:$openssl_prefix/lib:$curl_prefix/lib:$pcre_prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
export CFLAGS="-O2 -g0"
export CXXFLAGS="-O2 -g0"
export FFLAGS="-O2"
export CPPFLAGS="-I$libf2c_include -I$suitesparse_include -I$zlib_prefix/include -I$fftw_prefix/include -I$hdf5_prefix/include -I$qhull_source_dir/src -I$openssl_prefix/include -I$curl_prefix/include -I$pcre_prefix/include -I$rapidjson_source_dir/include -I$fast_float_source_dir/include"
export LDFLAGS="-L$f2c_root/target/lib -L$suitesparse_lib -L$zlib_prefix/lib -L$fftw_prefix/lib -L$hdf5_prefix/lib -L$qhull_build_dir -L$openssl_prefix/lib -L$curl_prefix/lib -L$pcre_prefix/lib"
export BLAS_LIBS="$openblas_library"
export LAPACK_LIBS="$openblas_library"
export OCTAVE_CLI_LTLDFLAGS="-all-static"

# Libtool probes the Fortran compiler's static-link flag even for a build where
# shared libraries are disabled.  fort77 translates the probe and then tries to
# link it as a host-style Fortran program; under the Cosmopolitan cross target
# that probe does not terminate on GitHub's hosted runner.  The final Octave
# link is driven by the Cosmopolitan C++ compiler and FLIBS is already pinned to
# the target libf2c archive, so this libtool capability probe is irrelevant to
# the static-only build.  Seed only the F77-tag cache entries needed to skip it.
export lt_cv_prog_compiler_pic_F77=
export lt_cv_prog_compiler_pic_works_F77=yes
export lt_cv_prog_compiler_static_works_F77=yes
export lt_cv_prog_compiler_c_o_F77=yes

configure_args=(
  --prefix=/zip
  --disable-shared
  --enable-static
  --enable-link-all-dependencies
  --enable-fortran-calling-convention=f2c
  --disable-docs
  --disable-java
  --disable-openmp
  --disable-readline
  --without-qt
  --without-x
  --without-opengl
  --without-fltk
  "--with-qhull_r=$qhull_library -lm"
  "--with-qhull_r-includedir=$qhull_source_dir/src"
  "--with-qhull_r-libdir=$qhull_build_dir"
  "--with-z=$zlib_library"
  "--with-z-includedir=$zlib_prefix/include"
  "--with-z-libdir=$zlib_prefix/lib"
  --without-bz2
  "--with-hdf5=$hdf5_library"
  "--with-hdf5-includedir=$hdf5_prefix/include"
  "--with-hdf5-libdir=$hdf5_prefix/lib"
  "--with-fftw3=$fftw_library"
  "--with-fftw3-includedir=$fftw_prefix/include"
  "--with-fftw3-libdir=$fftw_prefix/lib"
  "--with-fftw3f=$fftwf_library"
  "--with-fftw3f-includedir=$fftw_prefix/include"
  "--with-fftw3f-libdir=$fftw_prefix/lib"
  --disable-fftw-threads
  --without-glpk
  "--with-curl=$curl_library $openssl_ssl_library $openssl_crypto_library $zlib_library -pthread"
  "--with-curl-includedir=$curl_prefix/include"
  "--with-curl-libdir=$curl_prefix/lib"
  --without-sndfile
  --without-portaudio
  --without-magick
  --without-wayland-client
  --without-freetype
  --without-fontconfig
  --without-qrupdate
  "--with-suitesparseconfig=$suitesparse_config_library -lm"
  "--with-suitesparseconfig-includedir=$suitesparse_include"
  "--with-suitesparseconfig-libdir=$suitesparse_lib"
  "--with-amd=$amd_library"
  "--with-amd-includedir=$suitesparse_include"
  "--with-amd-libdir=$suitesparse_lib"
  "--with-camd=$camd_library"
  "--with-camd-includedir=$suitesparse_include"
  "--with-camd-libdir=$suitesparse_lib"
  "--with-colamd=$colamd_library"
  "--with-colamd-includedir=$suitesparse_include"
  "--with-colamd-libdir=$suitesparse_lib"
  "--with-ccolamd=$ccolamd_library"
  "--with-ccolamd-includedir=$suitesparse_include"
  "--with-ccolamd-libdir=$suitesparse_lib"
  "--with-cholmod=$cholmod_library $camd_library $ccolamd_library $colamd_library $amd_library"
  "--with-cholmod-includedir=$suitesparse_include"
  "--with-cholmod-libdir=$suitesparse_lib"
  --without-spqr
  --without-cxsparse
  "--with-umfpack=$umfpack_library"
  "--with-umfpack-includedir=$suitesparse_include"
  "--with-umfpack-libdir=$suitesparse_lib"
  --without-klu
  --without-sundials_nvecserial
  --without-sundials_ida
  "--with-arpack=$arpack_library"
  "--with-pcre2=$pcre_library"
  "--with-pcre2-includedir=$pcre_prefix/include"
  "--with-pcre2-libdir=$pcre_prefix/lib"
  "--with-blas=$openblas_library"
  "--with-lapack=$openblas_library"
)
printf '%s\n' "${configure_args[@]}" > "$evidence_dir/octave-configure-args.txt"

(
  cd "$octave_build_dir"
  printf 'OCTAVE_CORE_STAGE=octave-configure begin\n'
  if ! "$octave_source_dir/configure" "${configure_args[@]}" 2>&1 \
      | tee "$evidence_dir/octave-configure.txt"; then
    cp "$octave_build_dir/config.log" "$evidence_dir/octave-config.log" 2>/dev/null || true
    tail -n 300 "$evidence_dir/octave-configure.txt" >&2
    exit 1
  fi
  cp "$octave_build_dir/config.log" "$evidence_dir/octave-config.log"
  printf 'OCTAVE_CORE_STAGE=octave-configure pass\n'
)

{
  grep -E '^(SHARED_LIBS|STATIC_LIBS|FLIBS|ARPACK_LIBS|FFTW3_LIBS|FFTW3F_LIBS|HDF5_LIBS|QHULL_R_LIBS|QHULL_LIBS|CURL_LIBS|DL_LIBS|X11_LIBS|GNULIB_LINK_DEPS|LIBOCTAVE_LINK_DEPS|LIBOCTINTERP_LINK_DEPS|OCTAVE_LINK_DEPS)[[:space:]]*=' \
    "$octave_build_dir/Makefile" || true
  grep -E '^#define HAVE_(DLOPEN|LOADLIBRARY)_API' \
    "$octave_build_dir/config.h" || true
  grep -E '^#define (OCTAVE_HAVE_FAST_FLOAT|HAVE_RAPIDJSON|HAVE_SUITESPARSECONFIG|HAVE_AMD|HAVE_CAMD|HAVE_COLAMD|HAVE_CCOLAMD|HAVE_CHOLMOD|HAVE_UMFPACK|HAVE_ARPACK|HAVE_FFTW3|HAVE_FFTW3F|HAVE_FFTW|HAVE_HDF5|HAVE_QHULL|HAVE_CURL)' \
    "$octave_build_dir/config.h" || true
} > "$evidence_dir/octave-configure-static-state.txt"

grep -Eq '^SHARED_LIBS[[:space:]]*=[[:space:]]*no$' "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve SHARED_LIBS=no" >&2; exit 1; }
grep -Eq '^STATIC_LIBS[[:space:]]*=[[:space:]]*yes$' "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve STATIC_LIBS=yes" >&2; exit 1; }
grep -Fq "FLIBS = $libf2c -lm" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the target-only FLIBS value" >&2; exit 1; }
grep -Eq '^X11_LIBS[[:space:]]*=[[:space:]]*$' "$octave_build_dir/Makefile" \
  || { echo "Octave configure unexpectedly retained X11 link dependencies" >&2; exit 1; }
if grep -E '^(GNULIB_LINK_DEPS|LIBOCTAVE_LINK_DEPS|LIBOCTINTERP_LINK_DEPS|OCTAVE_LINK_DEPS)[[:space:]]*=' \
    "$octave_build_dir/Makefile" \
    | grep -E '(^|[[:space:]])-L/usr|/usr/(lib|local)|\.so([[:space:]]|$)|-lX(11|ext)' >/dev/null; then
  echo "Octave configure leaked host library paths into the static target link" >&2
  grep -E '^(GNULIB_LINK_DEPS|LIBOCTAVE_LINK_DEPS|LIBOCTINTERP_LINK_DEPS|OCTAVE_LINK_DEPS)[[:space:]]*=' \
    "$octave_build_dir/Makefile" >&2
  exit 1
fi
if grep -Eq '^#define HAVE_(DLOPEN|LOADLIBRARY)_API' "$octave_build_dir/config.h"; then
  echo "Octave static configure unexpectedly enabled a dynamic-loader API" >&2
  exit 1
fi
grep -Eq '^#define OCTAVE_HAVE_FAST_FLOAT[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable the pinned fast_float fallback" >&2; exit 1; }
grep -Eq '^#define HAVE_RAPIDJSON[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable the pinned RapidJSON headers" >&2; exit 1; }
grep -Eq '^#define HAVE_SUITESPARSECONFIG[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable SuiteSparse_config" >&2; exit 1; }
grep -Eq '^#define HAVE_AMD[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable AMD" >&2; exit 1; }
grep -Eq '^#define HAVE_CAMD[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable CAMD" >&2; exit 1; }
grep -Eq '^#define HAVE_COLAMD[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable COLAMD" >&2; exit 1; }
grep -Eq '^#define HAVE_CCOLAMD[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable CCOLAMD" >&2; exit 1; }
grep -Eq '^#define HAVE_CHOLMOD[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable CHOLMOD" >&2; exit 1; }
grep -Eq '^#define HAVE_UMFPACK[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable UMFPACK" >&2; exit 1; }
grep -Fq "CHOLMOD_LIBS = $cholmod_library $camd_library $ccolamd_library $colamd_library $amd_library" \
  "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the qualified CHOLMOD archive closure" >&2; exit 1; }
grep -Fq "CAMD_LIBS = $camd_library" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the qualified CAMD archive" >&2; exit 1; }
grep -Fq "COLAMD_LIBS = $colamd_library" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the qualified COLAMD archive" >&2; exit 1; }
grep -Fq "CCOLAMD_LIBS = $ccolamd_library" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the qualified CCOLAMD archive" >&2; exit 1; }
grep -Eq '^#define HAVE_ARPACK[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable ARPACK" >&2; exit 1; }
grep -Fq "ARPACK_LIBS = $arpack_library" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the qualified ARPACK archive" >&2; exit 1; }
grep -Eq '^#define HAVE_FFTW3[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable FFTW3" >&2; exit 1; }
grep -Eq '^#define HAVE_FFTW3F[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable FFTW3F" >&2; exit 1; }
grep -Eq '^#define HAVE_FFTW[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable the combined FFTW backend" >&2; exit 1; }
grep -Fq "FFTW3_LIBS = $fftw_library" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the qualified FFTW3 archive" >&2; exit 1; }
grep -Fq "FFTW3F_LIBS = $fftwf_library" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the qualified FFTW3F archive" >&2; exit 1; }
grep -Eq '^#define HAVE_HDF5[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable HDF5" >&2; exit 1; }
grep -Fq "HDF5_LIBS = $hdf5_library" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the qualified HDF5 archive" >&2; exit 1; }
grep -Eq '^#define HAVE_QHULL[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable Qhull" >&2; exit 1; }
grep -Fq "QHULL_LIBS = $qhull_library -lm" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the qualified Qhull archive" >&2; exit 1; }
grep -Eq '^#define HAVE_CURL[[:space:]]+1$' "$octave_build_dir/config.h" \
  || { echo "Octave configure did not enable curl" >&2; exit 1; }
grep -Fq "CURL_LIBS = $curl_library $openssl_ssl_library $openssl_crypto_library $zlib_library -pthread" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the qualified curl archive" >&2; exit 1; }
grep -Fq "LIBOCTINTERP_LINK_DEPS = $qhull_library -lm" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not propagate Qhull into liboctinterp link dependencies" >&2; exit 1; }
grep -Fq "OCTAVE_LINK_DEPS = $qhull_library -lm" "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not propagate Qhull into final Octave link dependencies" >&2; exit 1; }
grep -Fq 'STATIC_DLDFCN_BUILTINS = gzip convhulln __delaunayn__' "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the static DLD built-in selection" >&2; exit 1; }
grep -Fq 'STATIC_DLDFCN_OBJECTS = $(if $(filter no,$(SHARED_LIBS)),libinterp/dldfcn/gzip_la-gzip.lo libinterp/dldfcn/convhulln_la-convhulln.lo libinterp/dldfcn/__delaunayn___la-__delaunayn__.lo,)' \
  "$octave_build_dir/Makefile" \
  || { echo "Octave configure did not preserve the static DLD object selection" >&2; exit 1; }

printf 'OCTAVE_CORE_STAGE=octave-libtool-f77-smoke begin\n'
smoke_log="$evidence_dir/octave-libtool-f77-smoke.txt"
smoke_source="$octave_source_dir/liboctave/util/d1mach.f"
smoke_c="$work_dir/d1mach-f2c-smoke.c"
smoke_object="$work_dir/d1mach-f2c-smoke.o"

printf 'OCTAVE_CORE_STAGE=octave-f2c-translate-smoke begin\n'
if ! timeout --signal=TERM --kill-after=5s 30s \
    "$host_f2c" -R -Nn802 < "$smoke_source" > "$smoke_c" \
    2> "$evidence_dir/octave-f2c-translate-smoke.txt"; then
  cat "$evidence_dir/octave-f2c-translate-smoke.txt" >&2
  exit 1
fi
cat "$evidence_dir/octave-f2c-translate-smoke.txt"
printf 'OCTAVE_CORE_STAGE=octave-f2c-translate-smoke pass lines=%s bytes=%s\n' \
  "$(wc -l < "$smoke_c")" "$(wc -c < "$smoke_c")"

printf 'OCTAVE_CORE_STAGE=octave-f2c-real-return-smoke begin\n'
real_return_source="$octave_source_dir/liboctave/external/blas-xtra/xsdot.f"
real_return_c="$work_dir/xsdot-f2c-smoke.c"
real_return_log="$evidence_dir/octave-f2c-real-return-smoke.txt"
if ! timeout --signal=TERM --kill-after=5s 30s \
    "$host_f2c" -R -Nn802 < "$real_return_source" > "$real_return_c" \
    2> "$real_return_log"; then
  cat "$real_return_log" >&2
  exit 1
fi
cat "$real_return_log"
grep -n 'sdot_' "$real_return_c" | tee -a "$real_return_log"
if ! grep -Fq 'extern real sdot_' "$real_return_c"; then
  echo "f2c -R did not preserve the REAL-return BLAS ABI for xsdot" >&2
  exit 1
fi
if grep -Fq 'extern doublereal sdot_' "$real_return_c"; then
  echo "f2c unexpectedly promoted the xsdot BLAS return type to double" >&2
  exit 1
fi
printf 'OCTAVE_CORE_STAGE=octave-f2c-real-return-smoke pass\n'

printf 'OCTAVE_CORE_STAGE=octave-f2c-compile-smoke begin\n'
if ! timeout --signal=TERM --kill-after=5s 60s \
    "$fort77_cc_wrapper" -O2 -ffast-math -I"$libf2c_include" -c "$smoke_c" -o "$smoke_object" \
    > "$evidence_dir/octave-f2c-compile-smoke.txt" 2>&1; then
  cat "$evidence_dir/octave-f2c-compile-smoke.txt" >&2
  exit 1
fi
cat "$evidence_dir/octave-f2c-compile-smoke.txt"
printf 'OCTAVE_CORE_STAGE=octave-f2c-compile-smoke pass\n'

(
  cd "$octave_build_dir"
  timeout --signal=TERM --kill-after=10s 90s \
    ./libtool --tag=F77 --mode=compile "$F77" -v -O2 -c \
      -o cosmo-f77-smoke.lo "$smoke_source" \
    2>&1 | tee "$smoke_log"
) &
smoke_pid=$!
while kill -0 "$smoke_pid" 2>/dev/null; do
  sleep 20
  if kill -0 "$smoke_pid" 2>/dev/null; then
    printf 'OCTAVE_CORE_STAGE=octave-libtool-f77-smoke running\n'
  fi
done
if ! wait "$smoke_pid"; then
  cat "$smoke_log" >&2
  exit 1
fi
if ! grep -Fq 'Running "f2c -R ' "$smoke_log"; then
  echo "libtool F77 smoke did not inject f2c -R inside the fort77 wrapper" >&2
  cat "$smoke_log" >&2
  exit 1
fi
printf 'OCTAVE_CORE_STAGE=octave-libtool-f77-smoke pass\n'

printf 'OCTAVE_CORE_STAGE=octave-built-sources begin\n'
if ! make -C "$octave_build_dir" -j"$jobs" -f Makefile -f - cosmo-built-sources \
    > "$evidence_dir/octave-built-sources.txt" 2>&1 <<'MAKE'; then
.PHONY: cosmo-built-sources
cosmo-built-sources: $(BUILT_SOURCES)
MAKE
  tail -n 400 "$evidence_dir/octave-built-sources.txt" >&2
  exit 1
fi
cat "$evidence_dir/octave-built-sources.txt"
grep -Fq 'Fgzip (' "$octave_build_dir/libinterp/builtin-defun-decls.h" \
  || { echo "Octave built-in declarations did not include static gzip" >&2; exit 1; }
grep -Fq 'Fconvhulln (' "$octave_build_dir/libinterp/builtin-defun-decls.h" \
  || { echo "Octave built-in declarations did not include static convhulln" >&2; exit 1; }
grep -Fq 'F__delaunayn__ (' "$octave_build_dir/libinterp/builtin-defun-decls.h" \
  || { echo "Octave built-in declarations did not include static __delaunayn__" >&2; exit 1; }
if grep -Fq 'Fbzip2 (' "$octave_build_dir/libinterp/builtin-defun-decls.h"; then
  echo "Octave static DLD registry unexpectedly included bzip2" >&2
  exit 1
fi
printf 'OCTAVE_CORE_STAGE=octave-built-sources pass\n'

printf 'OCTAVE_CORE_STAGE=octave-build begin\n'
if ! make -C "$octave_build_dir" -j"$jobs" src/octave-cli 2>&1 \
    | tee "$evidence_dir/octave-build.txt"; then
  tail -n 400 "$evidence_dir/octave-build.txt" >&2
  exit 1
fi
grep -Fq 'new octave_builtin (Fgzip, "gzip"' "$octave_build_dir/libinterp/builtins.cc" \
  || { echo "Octave built-in registry did not include static gzip" >&2; exit 1; }
grep -Fq 'new octave_builtin (Fconvhulln, "convhulln"' "$octave_build_dir/libinterp/builtins.cc" \
  || { echo "Octave built-in registry did not include static convhulln" >&2; exit 1; }
grep -Fq 'new octave_builtin (F__delaunayn__, "__delaunayn__"' "$octave_build_dir/libinterp/builtins.cc" \
  || { echo "Octave built-in registry did not include static __delaunayn__" >&2; exit 1; }
if grep -Fq 'new octave_builtin (Fbzip2, "bzip2"' "$octave_build_dir/libinterp/builtins.cc"; then
  echo "Octave static DLD registry unexpectedly included bzip2" >&2
  exit 1
fi
printf 'OCTAVE_CORE_STAGE=octave-build pass\n'

linked_executable=""
for candidate in \
  "$octave_build_dir/src/.libs/octave-cli" \
  "$octave_build_dir/src/octave-cli"; do
  if [[ -f "$candidate" ]] && file "$candidate" | grep -q 'ELF'; then
    linked_executable="$candidate"
    break
  fi
done
if [[ -z "$linked_executable" ]]; then
  echo "unable to locate linked octave-cli ELF executable" >&2
  file "$octave_build_dir/src/octave-cli" 2>/dev/null || true
  file "$octave_build_dir/src/.libs/octave-cli" 2>/dev/null || true
  exit 1
fi

ape_executable="$output_dir/octave-cli.com"
cosmo_emit_image "$objcopy" "$linked_executable" "$ape_executable"
linked_elf="$output_dir/octave-cli-linked.elf"
cp "$linked_executable" "$linked_elf"
chmod 0644 "$linked_elf"

standard_scripts_dir="$output_dir/share/octave/$OCTAVE_VERSION/m"
mkdir -p "$standard_scripts_dir"
cp -R "$octave_source_dir/scripts/." "$standard_scripts_dir/"
cp "$octave_source_dir/COPYING" "$output_dir/COPYING"

script_probe="$output_dir/octave-m-script-probe.m"
printf '%s\n' 'disp ("OCTAVE_M_SCRIPT=pass");' > "$script_probe"
contract_probe="$output_dir/octave_runtime_contract.m"
cp "$repo_root/test/octave_runtime_contract.m" "$contract_probe"
bridge_transport_probe="$output_dir/cosmopolitan_companion_transport.m"
cp "$repo_root/test/cosmopolitan_companion_transport.m" "$bridge_transport_probe"
native_tk_companion="$output_dir/cosmopolitan_native_tk_companion.tcl"
cp "$repo_root/test/cosmopolitan_native_tk_companion.tcl" "$native_tk_companion"
native_tk_probe="$output_dir/cosmopolitan_native_tk_integration.m"
cp "$repo_root/test/cosmopolitan_native_tk_integration.m" "$native_tk_probe"
eigs_script="$output_dir/eigs.m"
cp "$octave_source_dir/scripts/sparse/eigs.m" "$eigs_script"
convhull_script="$output_dir/convhull.m"
delaunay_script="$output_dir/delaunay.m"
delaunayn_script="$output_dir/delaunayn.m"
cp "$octave_source_dir/scripts/geometry/convhull.m" "$convhull_script"
cp "$octave_source_dir/scripts/geometry/delaunay.m" "$delaunay_script"
cp "$octave_source_dir/scripts/geometry/delaunayn.m" "$delaunayn_script"
python3 - "$delaunayn_script" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
old = "  if (! isequal (T, 0))  # skip trivial simplex check if no simplexes"
new = "  if (numel (T) != 1 || T != 0)  # skip trivial simplex check if no simplexes"
if text.count(old) != 1:
    raise SystemExit(f"expected one delaunayn isequal guard, found {text.count(old)}")
path.write_text(text.replace(old, new, 1), encoding="utf-8")
PY
printf 'OCTAVE_CORE_STAGE=geometry-script-closure pass helpers=none\n'
numerical_parity_probe="$output_dir/cosmopolitan_numerical_runtime.m"
cat > "$numerical_parity_probe" <<'M'
function cosmopolitan_numerical_runtime ()
  if (! strcmp (OCTAVE_VERSION, "11.3.0"))
    error ("unexpected Octave version");
  endif

  A = sparse ([4, -1; -1, 4]);
  b = [1; 2];
  x = A \ b;
  if (norm (A * x - b) >= 1e-12)
    error ("sparse solve parity failed");
  endif

  e = eigs (sparse (diag (1:5)), 1);
  if (abs (e - 5) >= 1e-8)
    error ("eigs parity failed");
  endif

  f = fft ([1, 2, 3, 4]);
  if (numel (f) != 4 || norm (f - [10, -2+2i, -2, -2-2i], Inf) >= 1e-12)
    error ("FFT parity failed");
  endif

  p = [0, 0; 1, 0; 0, 1; 1, 1];
  k = convhull (p(:,1), p(:,2));
  if (numel (k) < 4)
    error ("convhull parity failed");
  endif
  t = delaunay (p(:,1), p(:,2));
  if (rows (t) < 2)
    error ("delaunay parity failed");
  endif

  fn = [tempname(), ".h5"];
  q = [8, 1, 6; 3, 5, 7; 4, 9, 2];
  save ("-hdf5", fn, "q");
  clear q;
  load (fn);
  if (norm (q - [8, 1, 6; 3, 5, 7; 4, 9, 2], Inf) != 0)
    error ("HDF5 parity failed");
  endif
  unlink (fn);

  fn = tempname ();
  fid = fopen (fn, "w");
  if (fid < 0)
    error ("unable to create curl file URL probe input");
  endif
  fputs (fid, "curl-ok");
  fclose (fid);
  txt = urlread (["file://" fn]);
  unlink (fn);
  if (! strcmp (txt, "curl-ok"))
    error ("curl file URL parity failed");
  endif

  if (isempty (jsonencode (struct ("a", 1))))
    error ("JSON parity failed");
  endif
  disp ("COSMOPOLITAN_NUMERICAL_RUNTIME=pass");
endfunction
M
static_dld_probe="$output_dir/octave-static-dld-probe.m"
cat > "$static_dld_probe" <<'M'
if (exist ("gzip", "builtin") != 5)
  error ("static gzip DLD function was not registered as a built-in");
endif
if (exist ("convhulln", "builtin") != 5)
  error ("static convhulln DLD function was not registered as a built-in");
endif
if (exist ("__delaunayn__", "builtin") != 5)
  error ("static __delaunayn__ DLD function was not registered as a built-in");
endif

points = [0, 0; 1, 0; 0, 1; 1, 1];
hull = convhulln (points);
if (rows (hull) < 4)
  error ("static convhulln DLD function returned an incomplete hull");
endif
triangles = __delaunayn__ (points, "Qt Qbb Qc Qz");
if (rows (triangles) < 2)
  error ("static __delaunayn__ DLD function returned an incomplete triangulation");
endif

input_file = [tempname(), ".txt"];
fid = fopen (input_file, "wb");
if (fid < 0)
  error ("unable to create static DLD gzip probe input");
endif
fwrite (fid, "cosmopolitan static dld probe");
fclose (fid);

compressed_files = gzip (input_file);
if (numel (compressed_files) != 1 || exist (compressed_files{1}, "file") != 2)
  error ("static gzip DLD function did not create its output");
endif
unlink (input_file);
unlink (compressed_files{1});

loader_file = "cosmo_external_loader_probe.oct";
loader_mex_file = "cosmo_external_mex_probe.mex";
fid = fopen (loader_file, "wb");
if (fid < 0)
  error ("unable to create external module rejection probe");
endif
fwrite (fid, "not a shared library");
fclose (fid);
fid = fopen (loader_mex_file, "wb");
if (fid < 0)
  error ("unable to create external MEX rejection probe");
endif
fwrite (fid, "not a shared library");
fclose (fid);
oct_loader_rejected = false;
try
  cosmo_external_loader_probe ();
catch err
  oct_loader_rejected = ! isempty (strfind (err.message, ...
    "support for dynamically loaded libraries was unavailable or disabled when liboctave was built"));
end_try_catch

mex_loader_rejected = false;
try
  cosmo_external_mex_probe ();
catch err
  mex_loader_rejected = ! isempty (strfind (err.message, ...
    "support for dynamically loaded libraries was unavailable or disabled when liboctave was built"));
end_try_catch

unlink (loader_file);
unlink (loader_mex_file);
if (! oct_loader_rejected || ! mex_loader_rejected)
  error ("external .oct/MEX loading did not fail with the static-build diagnostic");
endif

disp ("OCTAVE_STATIC_DLD:gzip=pass");
M

tls_probe_dir="$output_dir/tls-probe"
mkdir -p "$tls_probe_dir"
cat > "$tls_probe_dir/openssl.cnf" <<'EOF'
[req]
distinguished_name=req_dn
prompt=no

[req_dn]
CN=placeholder
EOF
openssl req -x509 -newkey rsa:2048 -nodes \
  -config "$tls_probe_dir/openssl.cnf" \
  -keyout "$tls_probe_dir/ca.key" \
  -out "$tls_probe_dir/ca.crt" \
  -subj '/CN=Cosmopolitan Octave Test CA' \
  -days 14 \
  > "$evidence_dir/tls-ca-generate.txt" 2>&1
openssl req -newkey rsa:2048 -nodes \
  -config "$tls_probe_dir/openssl.cnf" \
  -keyout "$tls_probe_dir/server.key" \
  -out "$tls_probe_dir/server.csr" \
  -subj '/CN=localhost' \
  > "$evidence_dir/tls-server-request.txt" 2>&1
cat > "$tls_probe_dir/server.ext" <<'EOF'
subjectAltName=DNS:localhost,IP:127.0.0.1
extendedKeyUsage=serverAuth
EOF
openssl x509 -req \
  -in "$tls_probe_dir/server.csr" \
  -CA "$tls_probe_dir/ca.crt" \
  -CAkey "$tls_probe_dir/ca.key" \
  -CAcreateserial \
  -out "$tls_probe_dir/server.crt" \
  -days 14 \
  -extfile "$tls_probe_dir/server.ext" \
  > "$evidence_dir/tls-server-sign.txt" 2>&1
cat > "$tls_probe_dir/https_server.py" <<'PY'
import http.server
from pathlib import Path
import ssl
import sys


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = b"https-ok"
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        pass


certificate, private_key, port_file = sys.argv[1:4]
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(certificate, private_key)
server.socket = context.wrap_socket(server.socket, server_side=True)
Path(port_file).write_text(str(server.server_address[1]), encoding="ascii")
server.serve_forever()
PY
(
  cd "$tls_probe_dir"
  sha256sum ca.crt server.crt server.key https_server.py > SHA256SUMS
)
printf 'OCTAVE_CORE_STAGE=tls-probe-assets pass\n'

linux_output="$(OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
  cosmo_run_ape "$toolchain_dir" "$ape_executable" --quiet --no-history --no-init-file --no-site-file --no-init-path \
  --eval 'disp(1+1)' 2>&1)"
printf '%s\n' "$linux_output"
if ! printf '%s\n' "$linux_output" | tr -d '\r' | grep -qx '2'; then
  echo "unexpected octave-cli core probe output" >&2
  exit 1
fi

blas_output="$(OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
  cosmo_run_ape "$toolchain_dir" "$ape_executable" --quiet --no-history --no-init-file --no-site-file --no-init-path \
  --eval 'C=[1,2;3,4]*[5,6;7,8]; disp(C(1,1))' 2>&1)"
printf '%s\n' "$blas_output"
if ! printf '%s\n' "$blas_output" | tr -d '\r' | grep -qx '19'; then
  echo "unexpected octave-cli BLAS probe output" >&2
  exit 1
fi

f2c_builtin_output="$(OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
  cosmo_run_ape "$toolchain_dir" "$ape_executable" --quiet --no-history --no-init-file --no-site-file --no-init-path \
  --eval 'disp(abs(besselj(1,1)-0.4400505857449335) < 1e-12)' 2>&1)"
printf '%s\n' "$f2c_builtin_output"
if ! printf '%s\n' "$f2c_builtin_output" | tr -d '\r' | grep -qx '1'; then
  echo "unexpected octave-cli bundled-Fortran probe output" >&2
  exit 1
fi

fftw_output="$(OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
  cosmo_run_ape "$toolchain_dir" "$ape_executable" --quiet --no-history --no-init-file --no-site-file --no-init-path \
  --eval 'expected=[10,-2+2i,-2,-2-2i]; f=fft([1,2,3,4]); if (norm(f-expected,Inf)>=1e-12); error("FFTW double probe failed"); endif; fs=fft(single([1,2,3,4])); if (norm(double(fs)-expected,Inf)>=1e-5); error("FFTW single probe failed"); endif; disp("OCTAVE_OPTIONAL_DEPENDENCY:fftw=pass")' 2>&1)"
printf '%s\n' "$fftw_output"
if ! printf '%s\n' "$fftw_output" | tr -d '\r' \
    | grep -qx 'OCTAVE_OPTIONAL_DEPENDENCY:fftw=pass'; then
  echo "unexpected octave-cli FFTW probe output" >&2
  exit 1
fi

hdf5_output="$(OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
  cosmo_run_ape "$toolchain_dir" "$ape_executable" --quiet --no-history --no-init-file --no-site-file --no-init-path \
  --eval 'fn=[tempname() ".h5"]; q=[8,1,6;3,5,7;4,9,2]; save("-hdf5",fn,"q"); clear q; load(fn); if (norm(q-[8,1,6;3,5,7;4,9,2],Inf)!=0); error("HDF5 roundtrip probe failed"); endif; unlink(fn); disp("OCTAVE_OPTIONAL_DEPENDENCY:hdf5=pass")' 2>&1)"
printf '%s\n' "$hdf5_output"
if ! printf '%s\n' "$hdf5_output" | tr -d '\r' \
    | grep -qx 'OCTAVE_OPTIONAL_DEPENDENCY:hdf5=pass'; then
  echo "unexpected octave-cli HDF5 probe output" >&2
  exit 1
fi

qhull_output="$(OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
  cosmo_run_ape "$toolchain_dir" "$ape_executable" --quiet --no-history --no-init-file --no-site-file --no-init-path \
  --eval 'p=[0,0;1,0;0,1;1,1]; k=convhulln(p); if (rows(k)<4); error("Qhull hull probe failed"); endif; t=__delaunayn__(p,"Qt Qbb Qc Qz"); if (rows(t)<2); error("Qhull triangulation probe failed"); endif; disp("OCTAVE_OPTIONAL_DEPENDENCY:qhull=pass")' 2>&1)"
printf '%s\n' "$qhull_output"
if ! printf '%s\n' "$qhull_output" | tr -d '\r' \
    | grep -qx 'OCTAVE_OPTIONAL_DEPENDENCY:qhull=pass'; then
  echo "unexpected octave-cli Qhull probe output" >&2
  exit 1
fi

curl_file_output="$(OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
  cosmo_run_ape "$toolchain_dir" "$ape_executable" --quiet --no-history --no-init-file --no-site-file --no-init-path \
  --eval 'fn=tempname(); fid=fopen(fn,"w"); if (fid<0); error("curl file probe input failed"); endif; fputs(fid,"curl-ok"); fclose(fid); txt=urlread(["file://" fn]); unlink(fn); if (! strcmp(txt,"curl-ok")); error("curl file URL probe failed"); endif; disp("OCTAVE_OPTIONAL_DEPENDENCY:curl-file=pass")' 2>&1)"
printf '%s\n' "$curl_file_output"
if ! printf '%s\n' "$curl_file_output" | tr -d '\r' \
    | grep -qx 'OCTAVE_OPTIONAL_DEPENDENCY:curl-file=pass'; then
  echo "unexpected octave-cli curl file URL probe output" >&2
  exit 1
fi

tls_port_file="$tls_probe_dir/port"
rm -f "$tls_port_file"
python3 "$tls_probe_dir/https_server.py" \
  "$tls_probe_dir/server.crt" "$tls_probe_dir/server.key" "$tls_port_file" \
  > "$evidence_dir/tls-server-run.txt" 2>&1 &
tls_server_pid=$!
cleanup_tls_server() {
  kill "$tls_server_pid" >/dev/null 2>&1 || true
  wait "$tls_server_pid" >/dev/null 2>&1 || true
}
for ((attempt = 0; attempt < 100; attempt += 1)); do
  if [[ -s "$tls_port_file" ]]; then
    break
  fi
  if ! kill -0 "$tls_server_pid" >/dev/null 2>&1; then
    cat "$evidence_dir/tls-server-run.txt" >&2 || true
    echo "local HTTPS qualification server exited early" >&2
    exit 1
  fi
  sleep 0.1
done
if [[ ! -s "$tls_port_file" ]]; then
  cleanup_tls_server
  echo "local HTTPS qualification server did not publish a port" >&2
  exit 1
fi
tls_port="$(cat "$tls_port_file")"
set +e
https_output="$(CURLOPT_CAINFO="$tls_probe_dir/ca.crt" \
  OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
  cosmo_run_ape "$toolchain_dir" "$ape_executable" --quiet --no-history --no-init-file --no-site-file --no-init-path \
  --eval "txt=urlread('https://localhost:$tls_port/'); if (! strcmp(txt,'https-ok')); error('curl HTTPS probe failed'); endif; disp('OCTAVE_OPTIONAL_DEPENDENCY:curl-https=pass')" 2>&1)"
https_status=$?
set -e
printf '%s\n' "$https_output"
if [[ "$https_status" -ne 0 ]] \
    || ! printf '%s\n' "$https_output" | tr -d '\r' \
      | grep -qx 'OCTAVE_OPTIONAL_DEPENDENCY:curl-https=pass'; then
  cleanup_tls_server
  echo "unexpected octave-cli curl HTTPS probe output" >&2
  exit 1
fi

https_trace_file="$evidence_dir/octave-linux-https-runtime-trace.txt"
forbidden_native_dependency_pattern='(^|[/\\])(lib)?(openblas|blas|cblas|lapack|lapacke|arpack|gfortran|quadmath|f2c|suitesparse(config|_config)?|amd|camd|colamd|ccolamd|umfpack|cholmod|spqr|klu|fftw3f?|hdf5|qhull(_r)?|curl|ssl|crypto|z(lib)?|pcre2-8|readline|ncurses(w)?|tinfo)[^/\\[:space:]]*\.(so(\.[0-9]+)*|dylib|dll)'
set +e
CURLOPT_CAINFO="$tls_probe_dir/ca.crt" \
  OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
  cosmo_run_ape "$toolchain_dir" "$ape_executable" --strace --quiet --no-history --no-init-file --no-site-file --no-init-path \
  --eval "txt=urlread('https://localhost:$tls_port/'); if (! strcmp(txt,'https-ok')); error('curl HTTPS probe failed'); endif; disp('OCTAVE_OPTIONAL_DEPENDENCY:curl-https=pass')" \
  > "$https_trace_file" 2>&1
https_trace_status=$?
set -e
if [[ "$https_trace_status" -ne 0 ]] \
    || ! grep -Fq 'OCTAVE_OPTIONAL_DEPENDENCY:curl-https=pass' "$https_trace_file"; then
  cleanup_tls_server
  tail -n 300 "$https_trace_file" >&2 || true
  echo "Cosmopolitan HTTPS runtime trace did not complete successfully" >&2
  exit 1
fi
if grep -Eai \
    "$forbidden_native_dependency_pattern" \
    "$https_trace_file" > "$evidence_dir/octave-linux-https-runtime-trace-native-deps.txt"; then
  cleanup_tls_server
  cat "$evidence_dir/octave-linux-https-runtime-trace-native-deps.txt" >&2
  echo "Cosmopolitan HTTPS trace referenced an external bundled native dependency" >&2
  exit 1
fi
cleanup_tls_server
printf 'OCTAVE_HTTPS_TRACE_NATIVE_DEPS=pass\n' \
  | tee "$evidence_dir/octave-linux-https-runtime-trace-audit.txt"

script_output="$(
  cd "$output_dir"
  OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
    cosmo_run_ape "$toolchain_dir" ./octave-cli.com --quiet --no-history --no-init-file --no-site-file \
    --no-init-path octave-m-script-probe.m 2>&1
)"
printf '%s\n' "$script_output"
if ! printf '%s\n' "$script_output" | tr -d '\r' | grep -qx 'OCTAVE_M_SCRIPT=pass'; then
  echo "unexpected octave-cli .m script probe output" >&2
  exit 1
fi

bridge_transport_status=0
bridge_transport_output="$(
  cd "$output_dir"
  OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
    cosmo_run_ape "$toolchain_dir" ./octave-cli.com --quiet --no-history --no-init-file --no-site-file \
    --no-init-path --eval "addpath(pwd); cosmopolitan_companion_transport()" 2>&1
)" || bridge_transport_status=$?
printf '%s\n' "$bridge_transport_output"
if [[ "$bridge_transport_status" -ne 0 ]]; then
  echo "Cosmopolitan companion transport probe exited with status $bridge_transport_status" >&2
  exit "$bridge_transport_status"
fi
if ! printf '%s\n' "$bridge_transport_output" | tr -d '\r' \
    | grep -qx 'COSMOPOLITAN_COMPANION_TRANSPORT:popen2=pass'; then
  echo "unexpected Cosmopolitan companion transport probe output" >&2
  exit 1
fi

numerical_parity_output="$(
  cd "$output_dir"
  OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
    cosmo_run_ape "$toolchain_dir" ./octave-cli.com --quiet --no-history --no-init-file --no-site-file \
    --no-init-path --eval "addpath(pwd); cosmopolitan_numerical_runtime()" 2>&1
)"
printf '%s\n' "$numerical_parity_output"
if ! printf '%s\n' "$numerical_parity_output" | tr -d '\r' \
    | grep -qx 'COSMOPOLITAN_NUMERICAL_RUNTIME=pass'; then
  echo "unexpected Cosmopolitan numerical parity probe output" >&2
  exit 1
fi

runtime_trace_file="$evidence_dir/octave-linux-runtime-trace.txt"
set +e
(
  cd "$output_dir"
  OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
    cosmo_run_ape "$toolchain_dir" ./octave-cli.com --strace --quiet --no-history --no-init-file --no-site-file \
    --no-init-path --eval "addpath(pwd); cosmopolitan_numerical_runtime()"
) > "$runtime_trace_file" 2>&1
runtime_trace_status=$?
set -e
if [[ "$runtime_trace_status" -ne 0 ]] \
    || ! grep -Fq 'COSMOPOLITAN_NUMERICAL_RUNTIME=pass' "$runtime_trace_file"; then
  tail -n 300 "$runtime_trace_file" >&2 || true
  echo "Cosmopolitan numerical runtime trace did not complete successfully" >&2
  exit 1
fi
if grep -Eai \
    "$forbidden_native_dependency_pattern" \
    "$runtime_trace_file" > "$evidence_dir/octave-linux-runtime-trace-native-deps.txt"; then
  cat "$evidence_dir/octave-linux-runtime-trace-native-deps.txt" >&2
  echo "Cosmopolitan runtime trace referenced an external bundled native dependency" >&2
  exit 1
fi
printf 'OCTAVE_RUNTIME_TRACE_NATIVE_DEPS=pass\n' \
  | tee "$evidence_dir/octave-linux-runtime-trace-audit.txt"

contract_output="$(
  cd "$output_dir"
  OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
    cosmo_run_ape "$toolchain_dir" ./octave-cli.com --quiet --no-history --no-init-file --no-site-file \
    --no-init-path --eval "addpath(pwd); octave_runtime_contract()" 2>&1
)"
printf '%s\n' "$contract_output"
if ! printf '%s\n' "$contract_output" | tr -d '\r' \
    | grep -qx 'OCTAVE_RUNTIME_CONTRACT=pass'; then
  echo "unexpected reduced runtime contract output" >&2
  exit 1
fi

static_dld_output="$(
  cd "$output_dir"
  OCTAVE_HOME= OCTAVE_EXEC_HOME= OCTAVE_PATH= \
    cosmo_run_ape "$toolchain_dir" ./octave-cli.com --quiet --no-history --no-init-file --no-site-file \
    --no-init-path octave-static-dld-probe.m 2>&1
)"
printf '%s\n' "$static_dld_output"
if ! printf '%s\n' "$static_dld_output" | tr -d '\r' \
    | grep -qx 'OCTAVE_STATIC_DLD:gzip=pass'; then
  echo "unexpected static DLD runtime probe output" >&2
  exit 1
fi

sha256sum "$ape_executable" > "$output_dir/octave-cli.com.sha256"
sha256sum "$linked_elf" > "$output_dir/octave-cli-linked.elf.sha256"
sha256sum "$script_probe" > "$output_dir/octave-m-script-probe.m.sha256"
sha256sum "$contract_probe" > "$output_dir/octave_runtime_contract.m.sha256"
sha256sum "$bridge_transport_probe" > "$output_dir/cosmopolitan_companion_transport.m.sha256"
sha256sum "$native_tk_companion" > "$output_dir/cosmopolitan_native_tk_companion.tcl.sha256"
sha256sum "$native_tk_probe" > "$output_dir/cosmopolitan_native_tk_integration.m.sha256"
sha256sum "$eigs_script" > "$output_dir/eigs.m.sha256"
sha256sum "$convhull_script" > "$output_dir/convhull.m.sha256"
sha256sum "$delaunay_script" > "$output_dir/delaunay.m.sha256"
sha256sum "$delaunayn_script" > "$output_dir/delaunayn.m.sha256"
sha256sum "$numerical_parity_probe" > "$output_dir/cosmopolitan_numerical_runtime.m.sha256"
sha256sum "$static_dld_probe" > "$output_dir/octave-static-dld-probe.m.sha256"

{
  printf 'octave_version=%s\n' "$OCTAVE_VERSION"
  printf 'octave_source_sha256=%s\n' "$OCTAVE_SHA256"
  printf 'cosmopolitan_version=%s\n' "$COSMOPOLITAN_VERSION"
  printf 'cosmocc_sha256=%s\n' "$COSMOCC_SHA256"
  printf 'architecture=%s\n' "$COSMO_ARCH"
  printf 'pcre2_version=%s\n' "$pcre_version"
  printf 'pcre2_source_sha256=%s\n' "$pcre_sha256"
  printf 'pcre2_library_sha256=%s\n' "$(sha256sum "$pcre_library" | awk '{print $1}')"
  printf 'zlib_version=%s\n' "$zlib_version"
  printf 'zlib_source_sha256=%s\n' "$zlib_sha256"
  printf 'zlib_library_sha256=%s\n' "$(sha256sum "$zlib_library" | awk '{print $1}')"
  printf 'fftw_version=%s\n' "$fftw_version"
  printf 'fftw_source_sha256=%s\n' "$fftw_sha256"
  printf 'fftw_library_sha256=%s\n' "$(sha256sum "$fftw_library" | awk '{print $1}')"
  printf 'fftwf_library_sha256=%s\n' "$(sha256sum "$fftwf_library" | awk '{print $1}')"
  printf 'hdf5_version=%s\n' "$hdf5_version"
  printf 'hdf5_source_sha256=%s\n' "$hdf5_sha256"
  printf 'hdf5_library_sha256=%s\n' "$(sha256sum "$hdf5_library" | awk '{print $1}')"
  printf 'qhull_version=%s\n' "$qhull_version"
  printf 'qhull_source_sha256=%s\n' "$qhull_sha256"
  printf 'qhull_library_sha256=%s\n' "$(sha256sum "$qhull_library" | awk '{print $1}')"
  printf 'openssl_version=%s\n' "$openssl_version"
  printf 'openssl_source_sha256=%s\n' "$openssl_sha256"
  printf 'openssl_ssl_library_sha256=%s\n' "$(sha256sum "$openssl_ssl_library" | awk '{print $1}')"
  printf 'openssl_crypto_library_sha256=%s\n' "$(sha256sum "$openssl_crypto_library" | awk '{print $1}')"
  printf 'curl_version=%s\n' "$curl_version"
  printf 'curl_source_sha256=%s\n' "$curl_sha256"
  printf 'curl_library_sha256=%s\n' "$(sha256sum "$curl_library" | awk '{print $1}')"
  printf 'rapidjson_version=%s\n' "$rapidjson_version"
  printf 'rapidjson_source_sha256=%s\n' "$rapidjson_sha256"
  printf 'fast_float_version=%s\n' "$FAST_FLOAT_VERSION"
  printf 'fast_float_source_sha256=%s\n' "$FAST_FLOAT_SHA256"
  printf 'openblas_library_sha256=%s\n' "$(sha256sum "$openblas_library" | awk '{print $1}')"
  printf 'arpack_library_sha256=%s\n' "$(sha256sum "$arpack_library" | awk '{print $1}')"
  printf 'libf2c_sha256=%s\n' "$(sha256sum "$libf2c" | awk '{print $1}')"
  printf 'suitesparse_config_sha256=%s\n' "$(sha256sum "$suitesparse_config_library" | awk '{print $1}')"
  printf 'amd_sha256=%s\n' "$(sha256sum "$amd_library" | awk '{print $1}')"
  printf 'camd_sha256=%s\n' "$(sha256sum "$camd_library" | awk '{print $1}')"
  printf 'colamd_sha256=%s\n' "$(sha256sum "$colamd_library" | awk '{print $1}')"
  printf 'ccolamd_sha256=%s\n' "$(sha256sum "$ccolamd_library" | awk '{print $1}')"
  printf 'cholmod_sha256=%s\n' "$(sha256sum "$cholmod_library" | awk '{print $1}')"
  printf 'umfpack_sha256=%s\n' "$(sha256sum "$umfpack_library" | awk '{print $1}')"
  printf 'octave_cli_sha256=%s\n' "$(sha256sum "$ape_executable" | awk '{print $1}')"
  printf 'octave_linked_elf_sha256=%s\n' "$(sha256sum "$linked_elf" | awk '{print $1}')"
  printf 'script_probe_sha256=%s\n' "$(sha256sum "$script_probe" | awk '{print $1}')"
  printf 'contract_probe_sha256=%s\n' "$(sha256sum "$contract_probe" | awk '{print $1}')"
  printf 'eigs_script_sha256=%s\n' "$(sha256sum "$eigs_script" | awk '{print $1}')"
  printf 'convhull_script_sha256=%s\n' "$(sha256sum "$convhull_script" | awk '{print $1}')"
  printf 'delaunay_script_sha256=%s\n' "$(sha256sum "$delaunay_script" | awk '{print $1}')"
  printf 'delaunayn_script_sha256=%s\n' "$(sha256sum "$delaunayn_script" | awk '{print $1}')"
  printf 'numerical_parity_probe_sha256=%s\n' "$(sha256sum "$numerical_parity_probe" | awk '{print $1}')"
  printf 'static_dld_builtins=gzip,convhulln,__delaunayn__\n'
  printf 'static_dld_probe_sha256=%s\n' "$(sha256sum "$static_dld_probe" | awk '{print $1}')"
  printf 'compiler=%s\n' "$($compiler --version | sed -n '1p')"
  printf 'cxx_compiler=%s\n' "$($cxx_compiler --version | sed -n '1p')"
  printf 'libcxx_gcc_forced_inline_fallback=disabled-for-static-build\n'
  printf 'f77=%s\n' "$F77"
  printf 'fort77=%s\n' "$fort77"
  printf 'fort77_cc=%s\n' "$fort77_cc_wrapper"
  printf 'fflags=%s\n' "$FFLAGS"
  printf 'flibs=%s\n' "$FLIBS"
  printf 'libtool_f77_pic_cache=%s\n' "$lt_cv_prog_compiler_pic_F77"
  printf 'libtool_f77_static_works_cache=%s\n' "$lt_cv_prog_compiler_static_works_F77"
  printf 'libtool_f77_c_o_cache=%s\n' "$lt_cv_prog_compiler_c_o_F77"
  printf 'f2c_char_arg_len_type=int\n'
  printf 'jobs=%s\n' "$jobs"
} > "$evidence_dir/octave-core-probe.txt"

file "$linked_executable" "$ape_executable" > "$evidence_dir/octave-file.txt"
printf '%s\n' "$linux_output" > "$evidence_dir/octave-linux-run.txt"
printf '%s\n' "$blas_output" > "$evidence_dir/octave-linux-blas-run.txt"
printf '%s\n' "$f2c_builtin_output" > "$evidence_dir/octave-linux-f2c-builtin-run.txt"
printf '%s\n' "$fftw_output" > "$evidence_dir/octave-linux-fftw-run.txt"
printf '%s\n' "$hdf5_output" > "$evidence_dir/octave-linux-hdf5-run.txt"
printf '%s\n' "$qhull_output" > "$evidence_dir/octave-linux-qhull-run.txt"
printf '%s\n' "$curl_file_output" > "$evidence_dir/octave-linux-curl-file-run.txt"
printf '%s\n' "$https_output" > "$evidence_dir/octave-linux-curl-https-run.txt"
printf '%s\n' "$script_output" > "$evidence_dir/octave-linux-m-script-run.txt"
printf '%s\n' "$numerical_parity_output" > "$evidence_dir/octave-linux-numerical-parity-run.txt"
printf '%s\n' "$contract_output" > "$evidence_dir/octave-linux-runtime-contract.txt"
printf '%s\n' "$static_dld_output" > "$evidence_dir/octave-linux-static-dld-run.txt"

cat "$evidence_dir/octave-core-probe.txt"
cat "$evidence_dir/octave-file.txt"
