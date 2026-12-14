#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: build_octave_runtime_windows_source.sh \
  --source-dir DIR --build-dir DIR --install-prefix DIR \
  --octave-version VERSION --mex-source FILE \
  [--configure-source-dir DIR] [--curl-prefix DIR]
  [--fft-backend fftw|fftpack-probe] [--jobs N]
  [--configure-only]

Build GNU Octave for the Windows headless minimal runtime using the pinned
GNU Octave Windows distribution as the compiler/dependency sysroot.  This
script must run inside that distribution's MSYS2 bash environment.
EOF
}

source_dir=""
configure_source_dir=""
build_dir=""
install_prefix=""
octave_version=""
mex_source=""
curl_prefix=""
fft_backend="fftw"
jobs="${NUMBER_OF_PROCESSORS:-2}"
stock_curl_la=""
stock_curl_la_hidden=""
if [[ "$jobs" =~ ^[0-9]+$ ]] && (( jobs > 4 )); then
  jobs=4
fi
configure_only=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source-dir) source_dir="$2"; shift 2 ;;
    --configure-source-dir) configure_source_dir="$2"; shift 2 ;;
    --build-dir) build_dir="$2"; shift 2 ;;
    --install-prefix) install_prefix="$2"; shift 2 ;;
    --octave-version) octave_version="$2"; shift 2 ;;
    --mex-source) mex_source="$2"; shift 2 ;;
    --curl-prefix) curl_prefix="$2"; shift 2 ;;
    --fft-backend) fft_backend="$2"; shift 2 ;;
    --jobs) jobs="$2"; shift 2 ;;
    --configure-only) configure_only=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'error: unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

for required in source_dir build_dir install_prefix octave_version mex_source; do
  if [[ -z "${!required}" ]]; then
    printf 'error: --%s is required\n' "${required//_/-}" >&2
    exit 2
  fi
done
case "$fft_backend" in
  fftw|fftpack-probe) ;;
  *) printf 'error: --fft-backend must be fftw or fftpack-probe\n' >&2; exit 2 ;;
esac
if [[ ! "$jobs" =~ ^[1-9][0-9]*$ ]]; then
  printf 'error: --jobs must be a positive integer\n' >&2
  exit 2
fi

export PATH="/mingw64/bin:/usr/bin"
export MSYSTEM=MINGW64
export MINGW_PREFIX=/mingw64
export MSYS2_PATH_TYPE=inherit
for tool in gcc g++ gfortran ar ranlib ld nm objdump strip dlltool make pkg-config perl python find; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf 'error: pinned Windows toolchain is missing %s\n' "$tool" >&2
    exit 1
  fi
done

source_dir="$(cd "$source_dir" && pwd -P)"
build_dir="$(mkdir -p "$build_dir" && cd "$build_dir" && pwd -P)"
mex_source="$(cd "$(dirname "$mex_source")" && pwd -P)/$(basename "$mex_source")"
canonical_source_dir="/usr/src/octave-$octave_version"
canonical_build_dir="/usr/src/octave-build"
if [[ -z "$configure_source_dir" ]]; then
  configure_source_dir="$source_dir"
fi
if [[ "$install_prefix" != /* ]]; then
  printf 'error: --install-prefix must be a stable MSYS absolute path, got %s\n' "$install_prefix" >&2
  exit 1
fi
if [[ "$configure_source_dir" == /* ]]; then
  configure_source_check="$configure_source_dir"
else
  configure_source_check="$build_dir/$configure_source_dir"
fi
if [[ ! -f "$configure_source_check/configure" ]]; then
  printf 'error: configure source is missing: %s/configure\n' "$configure_source_check" >&2
  exit 1
fi
if [[ -n "$curl_prefix" ]]; then
  if [[ "$curl_prefix" != /* ]]; then
    printf 'error: --curl-prefix must be a stable MSYS absolute path, got %s\n' "$curl_prefix" >&2
    exit 1
  fi
fi

if [[ -e "$install_prefix" ]]; then
  rm -rf "$install_prefix"
fi
rm -rf "$build_dir"/*

curl_transfer_source=""
curl_transfer_backup=""
stock_curl_la_hidden=""
cleanup_source_build() {
  if [[ -n "$stock_curl_la_hidden" && -f "$stock_curl_la_hidden" ]]; then
    mv "$stock_curl_la_hidden" "$stock_curl_la"
  fi
  if [[ -n "$curl_transfer_backup" && -f "$curl_transfer_backup" ]]; then
    cp -p "$curl_transfer_backup" "$curl_transfer_source"
    rm -f "$curl_transfer_backup"
  fi
}
trap cleanup_source_build EXIT

require_generated_fresh() {
  local generated="$1"
  local prerequisite="$2"
  if [[ ! -f "$source_dir/$generated" || ! -f "$source_dir/$prerequisite" ]]; then
    printf 'error: release source is missing generated/prerequisite pair: %s / %s\n' "$generated" "$prerequisite" >&2
    exit 1
  fi
  if [[ "$source_dir/$prerequisite" -nt "$source_dir/$generated" ]]; then
    printf 'error: release source would require an unavailable generator: %s is newer than %s\n' "$prerequisite" "$generated" >&2
    exit 1
  fi
}

require_generated_fresh configure configure.ac
require_generated_fresh Makefile.in Makefile.am
require_generated_fresh libgnu/Makefile.in libgnu/Makefile.am
require_generated_fresh test/Makefile.in test/Makefile.am
require_generated_fresh libinterp/parse-tree/lex.cc libinterp/parse-tree/lex.ll
require_generated_fresh libinterp/parse-tree/oct-parse.cc libinterp/parse-tree/oct-parse.yy
require_generated_fresh libinterp/parse-tree/oct-parse.h libinterp/parse-tree/oct-parse.yy
require_generated_fresh libinterp/parse-tree/oct-gperf.h libinterp/parse-tree/octave.gperf

# Octave 11.3 initializes every curl handle with FTP/SSH-specific options even
# when the linked libcurl was built without those protocols.  curl 8.23 returns
# CURLE_UNKNOWN_OPTION for CURLOPT_FTP_USE_EPSV, CURLOPT_POSTQUOTE and
# CURLOPT_QUOTE when FTP and SSH are compiled out, which leaves Octave's
# transfer object permanently failed before FILE/HTTP/HTTPS can run.  Guard
# those protocol-specific options using libcurl's runtime protocol list for
# every source variant so all variants compile the same Octave source.
curl_transfer_source="$source_dir/liboctave/util/url-transfer.cc"
curl_transfer_backup="$build_dir/url-transfer.cc.octave-runtime-original"
cp -p "$curl_transfer_source" "$curl_transfer_backup"
python - "$curl_transfer_source" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
old = """    // Don't use EPSV since connecting to sites that don't support it
    // will hang for some time (3 minutes?) before moving on to try PASV
    // instead.
    SETOPT (CURLOPT_FTP_USE_EPSV, false);
"""
new = """    // Don't use EPSV since connecting to sites that don't support it
    // will hang for some time (3 minutes?) before moving on to try PASV
    // instead.  A protocol-pruned libcurl can omit FTP entirely, in which
    // case setting an FTP-only option returns CURLE_UNKNOWN_OPTION.
    curl_version_info_data *protocol_data = curl_version_info(CURLVERSION_NOW);
    bool have_ftp = false;
    bool have_quote_protocol = false;
    if (protocol_data && protocol_data->protocols)
      for (const char * const *protocol = protocol_data->protocols;
           *protocol; protocol++)
        {
          std::string protocol_name (*protocol);
          if (protocol_name == "ftp")
            have_ftp = true;
          if (protocol_name == "ftp" || protocol_name == "scp"
              || protocol_name == "sftp")
            have_quote_protocol = true;
        }

    if (have_ftp)
      SETOPT (CURLOPT_FTP_USE_EPSV, false);
"""
old_quote = """    SETOPT (CURLOPT_POSTQUOTE, 0);
    SETOPT (CURLOPT_QUOTE, 0);
"""
new_quote = """    if (have_quote_protocol)
      {
        SETOPT (CURLOPT_POSTQUOTE, 0);
        SETOPT (CURLOPT_QUOTE, 0);
      }
"""

if new in text:
    if text.count(new) != 1:
        raise SystemExit("error: Octave curl FTP-option guard appears more than once")
elif text.count(old) == 1:
    text = text.replace(old, new, 1)
else:
    raise SystemExit("error: pinned Octave curl initialization contract changed")

if new_quote in text:
    if text.count(new_quote) != 1:
        raise SystemExit("error: Octave curl quote-option guard appears more than once")
elif text.count(old_quote) == 1:
    text = text.replace(old_quote, new_quote, 1)
else:
    raise SystemExit("error: pinned Octave curl quote initialization contract changed")

path.write_text(text, encoding="utf-8", newline="\n")
PY

export SOURCE_DATE_EPOCH=1780272000
export TZ=UTC
export LC_ALL=C
export LANG=C
unset JAVA_HOME JDK_HOME CLASSPATH
unset CONFIG_SITE CONFIG_SHELL MAKEFLAGS MFLAGS
unset CC CXX FC F77 AR RANLIB LD NM OBJDUMP STRIP DLLTOOL WINDRES
export CC=gcc
export CXX=g++
export FC=gfortran
export F77=gfortran
export AR=ar
export RANLIB=ranlib
export LD=ld
export NM=nm
export OBJDUMP=objdump
export STRIP=strip
export DLLTOOL=dlltool
export PYTHON=/usr/bin/python.exe
export PKG_CONFIG_PATH="/mingw64/lib/pkgconfig:/mingw64/share/pkgconfig"
export PKG_CONFIG_LIBDIR="$PKG_CONFIG_PATH"
export CPPFLAGS="-I/mingw64/include"
export LDFLAGS="-L/mingw64/lib -Wl,--no-insert-timestamp"
export BLAS_LIBS="-lblas"
export LAPACK_LIBS="-llapack"
export FLIBS="-lm -lgfortran -lmingw32 -lmingwex -lmsvcrt -lkernel32 -lquadmath -lpthread -ladvapi32 -lshell32 -luser32"

host_triplet="$(gcc -dumpmachine)"
if [[ "$host_triplet" != "x86_64-w64-mingw32" ]]; then
  printf 'error: expected MinGW x64 compiler target, got %s\n' "$host_triplet" >&2
  exit 1
fi
build_triplet="$host_triplet"

configure_c_flags="-O2 -g0"
configure_f_flags="-O2 -g0 -std=legacy -fexceptions"
native_source_dir="$(cygpath -am "$source_dir")"
native_canonical_source_dir="$(cygpath -am "$canonical_source_dir")"
native_build_dir="$(cygpath -am "$build_dir")"
native_mingw_prefix="$(cygpath -am /mingw64)"
native_usr_prefix="$(cygpath -am /usr)"
compile_c_map_flags=""
compile_f_map_flags=""
for map_kind in file macro debug; do
  map_flags=" -f${map_kind}-prefix-map=$source_dir=$canonical_source_dir"
  map_flags+=" -f${map_kind}-prefix-map=$canonical_source_dir=$canonical_source_dir"
  map_flags+=" -f${map_kind}-prefix-map=$native_source_dir=$canonical_source_dir"
  map_flags+=" -f${map_kind}-prefix-map=$native_canonical_source_dir=$canonical_source_dir"
  map_flags+=" -f${map_kind}-prefix-map=$build_dir=$canonical_build_dir"
  map_flags+=" -f${map_kind}-prefix-map=$native_build_dir=$canonical_build_dir"
  map_flags+=" -f${map_kind}-prefix-map=$native_mingw_prefix=/mingw64"
  map_flags+=" -f${map_kind}-prefix-map=$native_usr_prefix=/usr"
  compile_c_map_flags+="$map_flags"
  if [[ "$map_kind" != "macro" ]]; then
    compile_f_map_flags+="$map_flags"
  fi
done
compile_c_map_flags="${compile_c_map_flags# }"
compile_f_map_flags="${compile_f_map_flags# }"
compile_c_flags="$configure_c_flags $compile_c_map_flags"
compile_f_flags="$configure_f_flags $compile_f_map_flags"
export CFLAGS="$configure_c_flags"
export CXXFLAGS="$configure_c_flags"
export FFLAGS="$configure_f_flags"
export FCFLAGS="$configure_f_flags"

if [[ -n "$curl_prefix" ]]; then
  if [[ ! -f "$curl_prefix/lib/pkgconfig/libcurl.pc" ]]; then
    printf 'error: private libcurl pkg-config metadata is missing: %s\n' "$curl_prefix/lib/pkgconfig/libcurl.pc" >&2
    exit 1
  fi
  if [[ ! -f "$curl_prefix/lib/libcurl.la" ]]; then
    printf 'error: private libcurl libtool metadata is missing: %s\n' "$curl_prefix/lib/libcurl.la" >&2
    exit 1
  fi
  export PKG_CONFIG_PATH="$curl_prefix/lib/pkgconfig:$PKG_CONFIG_PATH"
  export PKG_CONFIG_LIBDIR="$PKG_CONFIG_PATH"
  export CURL_CPPFLAGS="-I$curl_prefix/include"
  export CURL_LDFLAGS="-L$curl_prefix/lib"
  curl_pkg_prefix="$(pkg-config --variable=prefix libcurl)"
  curl_prefix_native="$(cygpath -am "$curl_prefix")"
  curl_pkg_prefix_native="$(cygpath -am "$curl_pkg_prefix")"
  if [[ "${curl_pkg_prefix_native,,}" != "${curl_prefix_native,,}" ]]; then
    printf 'error: pkg-config selected libcurl outside the private prefix: %s\n' "$curl_pkg_prefix" >&2
    exit 1
  fi

  # Octave's generated libtool link adds GNULIB -L/mingw64/lib flags before
  # CURL_LDFLAGS.  If the pinned sysroot's stock libcurl.la remains visible,
  # libtool expands that archive before considering the private Schannel
  # provider even though configure selected the private prefix.  This toolchain
  # extraction is disposable, so hide only the stock curl libtool archive for
  # the duration of the source build and restore it on every exit path.
  stock_curl_la="/mingw64/lib/libcurl.la"
  stock_curl_la_hidden="/mingw64/lib/libcurl.la.octave-runtime-stock"
  if [[ ! -f "$stock_curl_la" ]]; then
    printf 'error: pinned sysroot stock libcurl archive is missing: %s\n' "$stock_curl_la" >&2
    exit 1
  fi
  if [[ -e "$stock_curl_la_hidden" ]]; then
    printf 'error: stale hidden stock libcurl archive exists: %s\n' "$stock_curl_la_hidden" >&2
    exit 1
  fi
  mv "$stock_curl_la" "$stock_curl_la_hidden"
fi

configure_args=(
  "--build=$build_triplet"
  "--host=$host_triplet"
  "--prefix=$install_prefix"
  "--srcdir=$configure_source_dir"
  "--disable-docs"
  "--disable-java"
  "--disable-readline"
  "--disable-dependency-tracking"
  "--disable-static"
  "--enable-shared"
  "--enable-relocate-all"
  "--without-qt"
  "--without-fltk"
  "--without-opengl"
  "--without-magick"
  "--without-freetype"
  "--without-fontconfig"
  "--without-qhull_r"
  "--without-glpk"
  "--without-portaudio"
  "--without-sndfile"
  "--without-sundials_nvecserial"
  "--without-sundials_ida"
  "--without-sundials_core"
  "--without-sundials_sunlinsolklu"
  "--with-pcre2-includedir=/mingw64/include"
  "--with-pcre2-libdir=/mingw64/lib"
  "--with-hdf5-includedir=/mingw64/include"
  "--with-hdf5-libdir=/mingw64/lib"
  "--with-qrupdate-includedir=/mingw64/include"
  "--with-qrupdate-libdir=/mingw64/lib"
  "--with-suitesparseconfig-includedir=/mingw64/include/suitesparse"
  "--with-suitesparseconfig-libdir=/mingw64/lib"
  "--with-amd-includedir=/mingw64/include/suitesparse"
  "--with-amd-libdir=/mingw64/lib"
  "--with-camd-includedir=/mingw64/include/suitesparse"
  "--with-camd-libdir=/mingw64/lib"
  "--with-colamd-includedir=/mingw64/include/suitesparse"
  "--with-colamd-libdir=/mingw64/lib"
  "--with-ccolamd-includedir=/mingw64/include/suitesparse"
  "--with-ccolamd-libdir=/mingw64/lib"
  "--with-cholmod-includedir=/mingw64/include/suitesparse"
  "--with-cholmod-libdir=/mingw64/lib"
  "--with-spqr-includedir=/mingw64/include/suitesparse"
  "--with-spqr-libdir=/mingw64/lib"
  "--with-cxsparse-includedir=/mingw64/include/suitesparse"
  "--with-cxsparse-libdir=/mingw64/lib"
  "--with-umfpack-includedir=/mingw64/include/suitesparse"
  "--with-umfpack-libdir=/mingw64/lib"
  "--with-klu-includedir=/mingw64/include/suitesparse"
  "--with-klu-libdir=/mingw64/lib"
  "--with-arpack-includedir=/mingw64/include/arpack"
  "--with-arpack-libdir=/mingw64/lib"
)
if [[ "$fft_backend" == "fftpack-probe" ]]; then
  configure_args+=("--without-fftw3" "--without-fftw3f")
else
  configure_args+=(
    "--with-fftw3-includedir=/mingw64/include"
    "--with-fftw3-libdir=/mingw64/lib"
    "--with-fftw3f-includedir=/mingw64/include"
    "--with-fftw3f-libdir=/mingw64/lib"
  )
fi
if [[ -n "$curl_prefix" ]]; then
  configure_args+=(
    "--with-curl-includedir=$curl_prefix/include"
    "--with-curl-libdir=$curl_prefix/lib"
  )
else
  configure_args+=(
    "--with-curl-includedir=/mingw64/include"
    "--with-curl-libdir=/mingw64/lib"
  )
fi
printf '%s\n' "${configure_args[@]}" > "$build_dir/configure-args.txt"

{
  printf 'gcc=%s\n' "$(gcc -dumpfullversion -dumpversion)"
  printf 'gxx=%s\n' "$(g++ -dumpfullversion -dumpversion)"
  printf 'gfortran=%s\n' "$(gfortran -dumpfullversion -dumpversion)"
  printf 'ld=%s\n' "$(ld --version | sed -n '1p')"
  printf 'make=%s\n' "$(make --version | sed -n '1p')"
  printf 'pkg_config=%s\n' "$(pkg-config --version)"
  printf 'python=%s\n' "$(python --version 2>&1)"
  printf 'perl=%s\n' "$(perl -e 'printf "%vd", $^V')"
  if [[ -n "$curl_prefix" ]]; then
    printf 'curl_libtool_provider=%s\n' "$curl_prefix/lib/libcurl.la"
    printf 'stock_curl_libtool_archive_suppressed=%s\n' "$stock_curl_la"
  fi
  printf 'octave_curl_protocol_option_guard=protocol-list-v2\n'
} | tee "$build_dir/toolchain.txt"
printf 'curl_prefix=%s\n' "${curl_prefix:-stock}"
printf 'fft_backend=%s\n' "$fft_backend"

pushd "$build_dir" >/dev/null
"$configure_source_dir/configure" "${configure_args[@]}" 2>&1 | tee configure.out

summary_value() {
  local label="$1"
  sed -n "s/^[[:space:]]*$label:[[:space:]]*//p" configure.out | tail -n 1
}

require_library() {
  local label="$1"
  local value
  value="$(summary_value "$label")"
  if [[ -z "$value" ]]; then
    printf 'error: required Octave configure dependency is missing: %s\n' "$label" >&2
    exit 1
  fi
}

require_disabled_library() {
  local label="$1"
  local value
  value="$(summary_value "$label")"
  if [[ -n "$value" ]]; then
    printf 'error: disabled Octave configure dependency is unexpectedly present: %s = %s\n' "$label" "$value" >&2
    exit 1
  fi
}

for required_library in \
  'AMD libraries' 'ARPACK libraries' 'BLAS libraries' 'BZ2 libraries' \
  'CAMD libraries' 'CCOLAMD libraries' 'CHOLMOD libraries' 'COLAMD libraries' \
  'CURL libraries' 'CXSPARSE libraries' 'HDF5 libraries' 'LAPACK libraries' \
  'PCRE libraries' 'QRUPDATE libraries' 'SPQR libraries' \
  'SuiteSparse config libraries' 'UMFPACK libraries' 'Z libraries'; do
  require_library "$required_library"
done

for disabled_library in \
  'FLTK libraries' 'fontconfig libraries' 'FreeType2 libraries' 'GLPK libraries' \
  'Magick++ libraries' 'OpenGL libraries' 'PortAudio libraries' 'QHULL libraries' 'Sndfile libraries' \
  'SUNDIALS core libraries' 'SUNDIALS IDA libraries' \
  'SUNDIALS NVECTOR libraries' 'SUNLINSOL KLU libraries'; do
  require_disabled_library "$disabled_library"
done

if ! grep -Eq '^[[:space:]]*Build Octave Qt GUI:[[:space:]]+no' configure.out; then
  printf 'error: Octave configure did not disable Qt GUI\n' >&2
  exit 1
fi
if ! grep -Eq '^[[:space:]]*HDF5 libraries:[[:space:]]+[^[:space:]]' configure.out; then
  printf 'error: Octave configure did not retain HDF5\n' >&2
  exit 1
fi
if ! grep -Eq '^[[:space:]]*CURL libraries:[[:space:]]+[^[:space:]]' configure.out; then
  printf 'error: Octave configure did not retain cURL\n' >&2
  exit 1
fi
if ! grep -Eq '^[[:space:]]*Build Java interface:[[:space:]]+no' configure.out; then
  printf 'error: Octave configure did not disable Java\n' >&2
  exit 1
fi
if ! grep -Eq '^[[:space:]]*Include support for GNU readline:[[:space:]]+no' configure.out; then
  printf 'error: Octave configure did not disable readline\n' >&2
  exit 1
fi
if ! grep -Eq '^[[:space:]]*Build docs:[[:space:]]+no' configure.out; then
  printf 'error: Octave configure did not disable documentation\n' >&2
  exit 1
fi
if [[ "$fft_backend" == "fftw" ]]; then
  require_library 'FFTW3 libraries'
  require_library 'FFTW3F libraries'
else
  # This branch is reached by fftpack-probe.  Octave 11.3's configure help
  # describes --without-fftw3/--without-fftw3f as selecting bundled FFTPACK,
  # but the exact pinned release tree has no liboctave/external/fftpack source
  # and dNDArray.cc/CNDArray.cc compile public FFT methods only with HAVE_FFTW.
  # The installed-runtime probe independently verifies the resulting behavior.
  require_disabled_library 'FFTW3 libraries'
  require_disabled_library 'FFTW3F libraries'
fi

# GNU libtool generated for the MinGW/MSYS host converts an @response-file
# path to backslashes before invoking ar.  Current GNU ar accepts the object
# paths inside that response file, but fails to open the response file itself
# when its name contains backslashes.  Keep just that filename in MSYS form.
libtool_script="$build_dir/libtool"
libtool_response_call='func_to_tool_file "$output_objdir/$libname.libcmd"'
libtool_response_fixed='func_to_tool_file "$output_objdir/$libname.libcmd" func_convert_file_msys_to_w32'
if [[ "$(grep -Fc "$libtool_response_call" "$libtool_script")" -ne 1 ]]; then
  printf 'error: expected one MinGW libtool response-file conversion site\n' >&2
  exit 1
fi
sed -i "s|$libtool_response_call|$libtool_response_fixed|" "$libtool_script"
if [[ "$(grep -Fc "$libtool_response_fixed" "$libtool_script")" -ne 1 ]]; then
  printf 'error: could not patch MinGW libtool response-file handling\n' >&2
  exit 1
fi

if [[ "$configure_only" -eq 1 ]]; then
  printf 'configure_only=pass\n'
  popd >/dev/null
  exit 0
fi

# Octave 11.3 has generated-file rules in several source subdirectories that
# do not carry dirstamp prerequisites.  Seed the empty directory structure so
# parallel out-of-tree builds have valid parents for those generated outputs.
while IFS= read -r -d '' source_subdir; do
  relative_subdir="${source_subdir#"$source_dir"/}"
  if [[ "$relative_subdir" != "$source_subdir" ]]; then
    mkdir -p "$build_dir/$relative_subdir"
  fi
done < <(find "$source_dir" -type d -print0)

make -j"$jobs" \
  CFLAGS="$compile_c_flags" \
  CXXFLAGS="$compile_c_flags" \
  FFLAGS="$compile_f_flags" \
  FCFLAGS="$compile_f_flags"
make install
popd >/dev/null

octave_cli="$install_prefix/bin/octave-cli.exe"
mkoctfile="$install_prefix/bin/mkoctfile.exe"
if [[ ! -x "$octave_cli" || ! -x "$mkoctfile" ]]; then
  printf 'error: source build did not install octave-cli.exe and mkoctfile.exe below %s/bin\n' "$install_prefix" >&2
  exit 1
fi

if [[ -n "$curl_prefix" ]]; then
  mapfile -t private_curl_dlls < <(find "$curl_prefix/bin" -maxdepth 1 -type f -iname 'libcurl*.dll' -print | sort)
  if [[ ${#private_curl_dlls[@]} -ne 1 ]]; then
    printf 'error: expected exactly one private libcurl DLL for import verification, found %d\n' "${#private_curl_dlls[@]}" >&2
    exit 1
  fi
  expected_curl_dll="$(basename "${private_curl_dlls[0]}")"
  mapfile -t installed_liboctave_dlls < <(find "$install_prefix/bin" -maxdepth 1 -type f -iname 'liboctave-*.dll' -print | sort)
  if [[ ${#installed_liboctave_dlls[@]} -ne 1 ]]; then
    printf 'error: expected exactly one installed liboctave DLL, found %d\n' "${#installed_liboctave_dlls[@]}" >&2
    exit 1
  fi
  liboctave_imports="$(objdump -p "${installed_liboctave_dlls[0]}" | sed -n 's/^[[:space:]]*DLL Name:[[:space:]]*//p')"
  if ! grep -Fxiq "$expected_curl_dll" <<<"$liboctave_imports"; then
    printf 'error: installed liboctave does not import private Schannel provider %s\n' "$expected_curl_dll" >&2
    printf '%s\n' "$liboctave_imports" >&2
    exit 1
  fi
  printf 'liboctave_curl_import=%s\n' "$expected_curl_dll"
fi

probe_dir="$build_dir/qualification"
mkdir -p "$probe_dir"
qualification_mex="$probe_dir/octave_runtime_mex_probe.mex"
build_path="$install_prefix/bin"
if [[ -n "$curl_prefix" ]]; then
  build_path="$build_path:$curl_prefix/bin"
fi
build_path="$build_path:/mingw64/bin:/usr/bin"
PATH="$build_path" \
OCTAVE_HOME="$install_prefix" \
OCTAVE_EXEC_HOME="$install_prefix" \
  "$mkoctfile" --mex -g0 "$mex_source" \
    '-Wl,--no-insert-timestamp' \
    '-Wl,--disable-auto-image-base' \
    '-Wl,--image-base,0x180000000' \
    '-Wl,-s' \
    -o "$qualification_mex"
if [[ ! -f "$qualification_mex" ]]; then
  printf 'error: deterministic MEX qualification probe was not produced\n' >&2
  exit 1
fi

printf 'install_prefix=%s\n' "$install_prefix"
printf 'configure_args_file=%s\n' "$build_dir/configure-args.txt"
printf 'qualification_mex=%s\n' "$qualification_mex"
