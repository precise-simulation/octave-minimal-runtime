#!/usr/bin/env bash
set -euo pipefail

PROFILE="headless-cli-minimal"
CONFIGURED_PREFIX="/private/tmp/octave-runtime"

usage() {
  cat <<'EOF'
Usage: build_octave_runtime_macos.sh \
  --source-dir DIR --build-dir DIR --destination DIR \
  --source-url URL --source-archive NAME --source-sha256 SHA256 \
  --arpack-prefix DIR --arpack-provenance-file FILE \
  [--openblas-prefix DIR] [--openblas-provenance-file FILE] \
  [--deployment-target VERSION] [--jobs N] [--graphics-support] [--validate]
EOF
}

source_dir=""
build_dir=""
destination=""
source_url=""
source_archive=""
source_sha256=""
arpack_prefix=""
arpack_provenance_file=""
openblas_prefix=""
openblas_prefix_explicit=0
openblas_provenance_file=""
deployment_target="15.0"
jobs="$(sysctl -n hw.ncpu 2>/dev/null || printf '3')"
validate=0
graphics_support=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source-dir) source_dir="$2"; shift 2 ;;
    --build-dir) build_dir="$2"; shift 2 ;;
    --destination) destination="$2"; shift 2 ;;
    --source-url) source_url="$2"; shift 2 ;;
    --source-archive) source_archive="$2"; shift 2 ;;
    --source-sha256) source_sha256="$2"; shift 2 ;;
    --arpack-prefix) arpack_prefix="$2"; shift 2 ;;
    --arpack-provenance-file) arpack_provenance_file="$2"; shift 2 ;;
    --openblas-prefix) openblas_prefix="$2"; openblas_prefix_explicit=1; shift 2 ;;
    --openblas-provenance-file) openblas_provenance_file="$2"; shift 2 ;;
    --deployment-target) deployment_target="$2"; shift 2 ;;
    --jobs) jobs="$2"; shift 2 ;;
    --graphics-support) graphics_support=1; PROFILE="qt-graphics"; shift ;;
    --validate) validate=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'error: unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ "$openblas_prefix_explicit" -eq 0 && -n "$openblas_provenance_file" ]]; then
  printf 'error: --openblas-prefix is required with --openblas-provenance-file\n' >&2
  exit 2
fi

for required_name in source_dir build_dir destination source_url source_archive source_sha256 arpack_prefix arpack_provenance_file; do
  if [[ -z "${!required_name}" ]]; then
    printf 'error: --%s is required\n' "${required_name//_/-}" >&2
    exit 2
  fi
done

OCTAVE_VERSION="${source_archive#octave-}"
OCTAVE_VERSION="${OCTAVE_VERSION%.tar.xz}"
if [[ ! "$OCTAVE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf 'error: --source-archive must be named octave-<version>.tar.xz: %s\n' "$source_archive" >&2
  exit 2
fi

for command_name in bash brew clang clang++ codesign file install_name_tool make otool python3 strip; do
  command -v "$command_name" >/dev/null 2>&1 || {
    printf 'error: required command is missing: %s\n' "$command_name" >&2
    exit 1
  }
done

script_dir="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
runtime_tool="$script_dir/macos_runtime_tool.py"
test -f "$runtime_tool"

source_dir="$(cd "$source_dir" && pwd -P)"
arpack_prefix="$(cd "$arpack_prefix" && pwd -P)"
arpack_provenance_file="$(cd "$(dirname "$arpack_provenance_file")" && pwd -P)/$(basename "$arpack_provenance_file")"
test -f "$arpack_provenance_file"
test -d "$arpack_prefix/lib/pkgconfig"
test -n "$(find "$arpack_prefix/lib" -maxdepth 1 -type f -name 'libarpack*.dylib' -print -quit)"
export MACOS_RUNTIME_ARCHITECTURE="${MACOS_RUNTIME_ARCHITECTURE:-$(uname -m)}"
case "$MACOS_RUNTIME_ARCHITECTURE" in
  arm64|x86_64) ;;
  *) printf 'error: unsupported macOS runtime architecture: %s\n' "$MACOS_RUNTIME_ARCHITECTURE" >&2; exit 1 ;;
esac
mkdir -p "$build_dir" "$destination"
build_dir="$(cd "$build_dir" && pwd -P)"
destination="$(cd "$destination" && pwd -P)"
test -x "$source_dir/configure"

canonical_source_dir="/private/tmp/octave-$OCTAVE_VERSION-source"
if [[ -e "$canonical_source_dir" || -L "$canonical_source_dir" ]]; then
  canonical_target="$(cd "$canonical_source_dir" 2>/dev/null && pwd -P || true)"
  if [[ "$canonical_target" != "$source_dir" ]]; then
    printf 'error: canonical source path already exists with a different target: %s\n' "$canonical_source_dir" >&2
    exit 1
  fi
else
  ln -s "$source_dir" "$canonical_source_dir"
fi

if [[ -n "$(find "$build_dir" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
  printf 'error: build directory must be empty: %s\n' "$build_dir" >&2
  exit 1
fi
if [[ -n "$(find "$destination" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
  printf 'error: destination must be empty: %s\n' "$destination" >&2
  exit 1
fi
if [[ -e "$CONFIGURED_PREFIX" ]]; then
  printf 'error: configured prefix already exists: %s\n' "$CONFIGURED_PREFIX" >&2
  exit 1
fi

gcc_prefix="$(brew --prefix gcc)"
gfortran="$(find "$gcc_prefix/bin" -maxdepth 1 -type f -name 'gfortran-*' | sort | tail -n 1)"
test -x "$gfortran"

gnu_sed_prefix="$(brew --prefix gnu-sed)"
fast_float_prefix="$(brew --prefix fast_float)"
fftw_prefix="$(brew --prefix fftw)"
hdf5_prefix="$(brew --prefix hdf5)"
if [[ "$openblas_prefix_explicit" -eq 1 ]]; then
  openblas_prefix="$(cd "$openblas_prefix" && pwd -P)"
  test -f "$openblas_prefix/lib/libopenblas.dylib"
  if [[ -z "$openblas_provenance_file" ]]; then
    printf 'error: --openblas-provenance-file is required with --openblas-prefix\n' >&2
    exit 2
  fi
  openblas_provenance_file="$(cd "$(dirname "$openblas_provenance_file")" && pwd -P)/$(basename "$openblas_provenance_file")"
  test -f "$openblas_provenance_file"
else
  openblas_prefix="$(brew --prefix openblas)"
fi
pcre2_prefix="$(brew --prefix pcre2)"
qhull_prefix="$(brew --prefix qhull)"
rapidjson_prefix="$(brew --prefix rapidjson)"
readline_prefix="$(brew --prefix readline)"
suitesparse_prefix="$(brew --prefix suite-sparse)"

export PATH="$gnu_sed_prefix/libexec/gnubin:$gcc_prefix/bin:$PATH"
export CC=clang
export CXX=clang++
export FC="$gfortran"
export F77="$gfortran"
export MACOSX_DEPLOYMENT_TARGET="$deployment_target"
configure_flags="-O2 -g0 -mmacosx-version-min=$deployment_target"
compile_flags="$configure_flags -ffile-prefix-map=$source_dir=/usr/src/octave-$OCTAVE_VERSION -fmacro-prefix-map=$source_dir=/usr/src/octave-$OCTAVE_VERSION -fdebug-prefix-map=$source_dir=/usr/src/octave-$OCTAVE_VERSION -ffile-prefix-map=$build_dir=/usr/src/octave-build -fmacro-prefix-map=$build_dir=/usr/src/octave-build -fdebug-prefix-map=$build_dir=/usr/src/octave-build"
export CFLAGS="$configure_flags"
export CXXFLAGS="$configure_flags"
export FFLAGS="$configure_flags"
export FCFLAGS="$configure_flags"
export CPPFLAGS="-I$fast_float_prefix/include -I$hdf5_prefix/include -I$rapidjson_prefix/include -I$readline_prefix/include -I$suitesparse_prefix/include"
export LDFLAGS="-mmacosx-version-min=$deployment_target -Wl,-headerpad_max_install_names -Wl,-no_implicit_dylibs -Wl,-rpath,$arpack_prefix/lib -L$arpack_prefix/lib -L$hdf5_prefix/lib -L$openblas_prefix/lib -L$readline_prefix/lib"
export BLAS_LIBS="-L$openblas_prefix/lib -lopenblas"
export LAPACK_LIBS="$BLAS_LIBS"
export PKG_CONFIG_PATH="$arpack_prefix/lib/pkgconfig:$fftw_prefix/lib/pkgconfig:$hdf5_prefix/lib/pkgconfig:$openblas_prefix/lib/pkgconfig:$pcre2_prefix/lib/pkgconfig:$qhull_prefix/lib/pkgconfig:$readline_prefix/lib/pkgconfig:$suitesparse_prefix/lib/pkgconfig"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1780272000}"
export TZ=UTC
export LANG=C
export LC_ALL=C
unset JAVA_HOME JDK_HOME

object_dir="$build_dir/obj"
probe_dir="$build_dir/probe"
mkdir -p "$object_dir" "$probe_dir"

configure_args=(
  "--prefix=$CONFIGURED_PREFIX"
  "--disable-docs"
  "--disable-java"
  "--disable-static"
  "--enable-relocate-all"
  "--enable-shared"
  "--with-hdf5-includedir=$hdf5_prefix/include"
  "--with-hdf5-libdir=$hdf5_prefix/lib"
  "--with-x=no"
  "--without-fltk"
  "--without-magick"
)
platform_plugin_arg=""
if [[ "$graphics_support" -eq 1 ]]; then
  qtbase_prefix="$(brew --prefix qtbase)"
  qttools_prefix="$(brew --prefix qttools)"
  qtcompat_prefix="$(brew --prefix qt5compat)"
  fontconfig_prefix="$(brew --prefix fontconfig)"
  freetype_prefix="$(brew --prefix freetype)"
  export PATH="$qtbase_prefix/bin:$qttools_prefix/bin:$PATH"
  export PKG_CONFIG_PATH="$qtbase_prefix/lib/pkgconfig:$qttools_prefix/lib/pkgconfig:$qtcompat_prefix/lib/pkgconfig:$PKG_CONFIG_PATH"
  export LDFLAGS="$LDFLAGS -L$fontconfig_prefix/lib -L$freetype_prefix/lib"
  qt_plugins="$("$qtbase_prefix/bin/qmake" -query QT_INSTALL_PLUGINS)"
  platform_plugin_arg="--qt-platform-plugin=$qt_plugins/platforms/libqcocoa.dylib"
  configure_args+=("--with-qt=6")
else
  configure_args+=("--without-qt" "--without-opengl")
fi
printf '%s\n' "${configure_args[@]}" > "$build_dir/configure-args.txt"

pushd "$object_dir" >/dev/null
"$canonical_source_dir/configure" "${configure_args[@]}" 2>&1 | tee "$build_dir/configure.out"
if [[ "$graphics_support" -eq 1 ]] &&
   ! grep -Eq '^[[:space:]]*Build Octave Qt GUI:[[:space:]]+yes' "$build_dir/configure.out"; then
  printf 'error: Octave configure did not enable Qt\n' >&2
  exit 1
fi
make -j"$jobs" CFLAGS="$compile_flags" CXXFLAGS="$compile_flags" FFLAGS="$compile_flags" FCFLAGS="$compile_flags"
make install
popd >/dev/null
test -x "$CONFIGURED_PREFIX/bin/octave-cli"

cat > "$probe_dir/octave_runtime_mex_probe.c" <<'EOF'
#include "mex.h"
void mexFunction(int nlhs, mxArray *plhs[], int nrhs, const mxArray *prhs[]) {
  double x = nrhs ? mxGetScalar(prhs[0]) : 0.0;
  if (nlhs) plhs[0] = mxCreateDoubleScalar(x + 1.0);
}
EOF
cat > "$probe_dir/octave_runtime_oct_probe.cc" <<'EOF'
#include <octave/oct.h>
#include <optional>
DEFUN_DLD (octave_runtime_oct_probe, args, nargout, "")
{
  (void) nargout;
  std::optional<double> x;
  if (args.length ())
    x = args(0).double_value ();
  return ovl (x.value_or (0.0) + 1.0);
}
EOF
"$CONFIGURED_PREFIX/bin/mkoctfile" --mex "$probe_dir/octave_runtime_mex_probe.c" -o "$probe_dir/octave_runtime_mex_probe.mex"
strip -x "$probe_dir/octave_runtime_mex_probe.mex"

cp -a "$CONFIGURED_PREFIX/." "$destination/"
rm -rf "$CONFIGURED_PREFIX"

qualification_dir="$destination/share/octave-minimal-runtime/qualification"
mkdir -p "$qualification_dir"
cp "$probe_dir/octave_runtime_mex_probe.c" "$qualification_dir/octave_runtime_mex_probe.c"
cp "$probe_dir/octave_runtime_mex_probe.mex" "$qualification_dir/octave_runtime_mex_probe.mex"
cp "$probe_dir/octave_runtime_oct_probe.cc" "$qualification_dir/octave_runtime_oct_probe.cc"

rm -rf "$destination/share/doc" "$destination/share/info" "$destination/share/man" "$destination/share/applications" "$destination/share/icons" "$destination/share/metainfo" "$destination/share/octave/$OCTAVE_VERSION/doc" "$destination/share/octave/$OCTAVE_VERSION/etc/tests" "$destination/share/octave/$OCTAVE_VERSION/locale"
if [[ "$graphics_support" -eq 0 ]]; then
  rm -rf "$destination/share/octave/$OCTAVE_VERSION/fonts"
fi
find "$destination" -type f \( -name '*.a' -o -name '*.la' \) -delete
rm -rf "$destination/lib/pkgconfig" "$destination/lib/cmake"

if [[ "$graphics_support" -eq 1 ]]; then
  test -x "$destination/bin/octave"
else
  find "$destination/bin" -mindepth 1 -maxdepth 1 \
    ! -name 'octave-cli' \
    ! -name "octave-cli-$OCTAVE_VERSION" \
    ! -name 'mkoctfile' \
    ! -name "mkoctfile-$OCTAVE_VERSION" \
    ! -name 'octave-config' \
    ! -name "octave-config-$OCTAVE_VERSION" \
    -exec rm -rf {} +
fi

mkoctfile_real_dir="$destination/libexec/octave-minimal-runtime"
mkoctfile_wrapper="$destination/bin/mkoctfile-$OCTAVE_VERSION"
mkdir -p "$mkoctfile_real_dir"
test -x "$mkoctfile_wrapper"
rm -f "$destination/bin/mkoctfile"
mv "$mkoctfile_wrapper" "$mkoctfile_real_dir/mkoctfile-$OCTAVE_VERSION.real"
cat > "$mkoctfile_wrapper" <<'EOF'
#!/bin/sh
set -eu
case "$0" in
  /*) launcher_path="$0" ;;
  *) launcher_path="$PWD/$0" ;;
esac
script_dir="$(CDPATH= cd -P -- "${launcher_path%/*}" && pwd)"
runtime_root="$(CDPATH= cd -P -- "$script_dir/.." && pwd)"

export OCTAVE_HOME="$runtime_root"
export OCTAVE_EXEC_HOME="$runtime_root"
export MACOSX_DEPLOYMENT_TARGET="@DEPLOYMENT_TARGET@"

: "${CC:=/usr/bin/clang}"
: "${CXX:=/usr/bin/clang++}"
: "${CXXLD:=$CXX}"
: "${CXXFLAGS:=-O2 -g0 -mmacosx-version-min=@DEPLOYMENT_TARGET@ -std=gnu++17}"
: "${F77:=gfortran}"
: "${CPPFLAGS:= }"
: "${LDFLAGS:=-mmacosx-version-min=@DEPLOYMENT_TARGET@ -Wl,-headerpad_max_install_names}"
: "${BLAS_LIBS:= }"
: "${LAPACK_LIBS:= }"
: "${FFTW3_LDFLAGS:= }"
: "${FFTW3F_LDFLAGS:= }"
: "${FLIBS:= }"
: "${OCT_LINK_OPTS:= }"
: "${OCT_LINK_DEPS:= }"
: "${OCTAVE_LINK_OPTS:= }"
export CC CXX CXXLD CXXFLAGS F77 CPPFLAGS LDFLAGS
export BLAS_LIBS LAPACK_LIBS FFTW3_LDFLAGS FFTW3F_LDFLAGS FLIBS
export OCT_LINK_OPTS OCT_LINK_DEPS OCTAVE_LINK_OPTS

exec "$runtime_root/libexec/octave-minimal-runtime/mkoctfile-@OCTAVE_VERSION@.real" "$@"
EOF
python3 - "$mkoctfile_wrapper" "$deployment_target" "$OCTAVE_VERSION" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
path.write_text(
    path.read_text(encoding="utf-8")
    .replace("@DEPLOYMENT_TARGET@", sys.argv[2])
    .replace("@OCTAVE_VERSION@", sys.argv[3]),
    encoding="utf-8",
)
PY
chmod 0755 "$mkoctfile_wrapper"
ln -s "mkoctfile-$OCTAVE_VERSION" "$destination/bin/mkoctfile"

octave_config_wrapper="$destination/bin/octave-config-$OCTAVE_VERSION"
test -x "$octave_config_wrapper"
rm -f "$destination/bin/octave-config"
mv "$octave_config_wrapper" "$mkoctfile_real_dir/octave-config-$OCTAVE_VERSION.real"
cat > "$octave_config_wrapper" <<'EOF'
#!/bin/sh
set -eu
case "$0" in
  /*) launcher_path="$0" ;;
  *) launcher_path="$PWD/$0" ;;
esac
script_dir="$(CDPATH= cd -P -- "${launcher_path%/*}" && pwd)"
runtime_root="$(CDPATH= cd -P -- "$script_dir/.." && pwd)"
export OCTAVE_HOME="$runtime_root"
export OCTAVE_EXEC_HOME="$runtime_root"
exec "$runtime_root/libexec/octave-minimal-runtime/octave-config-@OCTAVE_VERSION@.real" "$@"
EOF
python3 - "$octave_config_wrapper" "$OCTAVE_VERSION" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
path.write_text(
    path.read_text(encoding="utf-8").replace("@OCTAVE_VERSION@", sys.argv[2]),
    encoding="utf-8",
)
PY
chmod 0755 "$octave_config_wrapper"
ln -s "octave-config-$OCTAVE_VERSION" "$destination/bin/octave-config"

python3 - "$destination/include" "$source_dir" "$build_dir" "$OCTAVE_VERSION" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
replacements = (
    (sys.argv[2].encode(), f"/usr/src/octave-{sys.argv[4]}".encode()),
    (sys.argv[3].encode(), b"/usr/src/octave-build"),
)
rewritten = 0
if root.is_dir():
    for path in sorted(root.rglob("*"), key=lambda item: item.as_posix()):
        if not path.is_file() or path.is_symlink():
            continue
        data = path.read_bytes()
        sanitized = data
        for source, replacement in replacements:
            sanitized = sanitized.replace(source, replacement)
        if sanitized != data:
            path.write_bytes(sanitized)
            rewritten += 1
print(f"sanitized_installed_headers={rewritten}")
PY

mkdir -p "$destination/licenses"
if [[ -f "$source_dir/COPYING" ]]; then
  cp "$source_dir/COPYING" "$destination/licenses/GNU-Octave-COPYING"
fi

cat > "$destination/bin/octave-runtime" <<'EOF'
#!/bin/sh
set -eu
case "$0" in
  /*) launcher_path="$0" ;;
  *) launcher_path="$PWD/$0" ;;
esac
script_dir="$(CDPATH= cd -P -- "${launcher_path%/*}" && pwd)"
runtime_root="$(CDPATH= cd -P -- "$script_dir/.." && pwd)"
export OCTAVE_HOME="$runtime_root"
export OCTAVE_EXEC_HOME="$runtime_root"
export PATH="$runtime_root/bin:/usr/bin:/bin"
unset OCTAVE_PATH OCTAVE_SITE_INITFILE OCTAVE_VERSION_INITFILE
unset DYLD_LIBRARY_PATH DYLD_FALLBACK_LIBRARY_PATH DYLD_FRAMEWORK_PATH DYLD_INSERT_LIBRARIES
if [ "${0##*/}" = octave-runtime-qt ]; then
  unset QT_PLUGIN_PATH QT_QPA_PLATFORM_PLUGIN_PATH
  exec "$runtime_root/bin/octave" --no-gui --no-init-all "$@"
fi
exec "$runtime_root/bin/octave-cli" --no-window-system --no-init-all "$@"
EOF
chmod 0755 "$destination/bin/octave-runtime"
if [[ "$graphics_support" -eq 1 ]]; then
  ln -s octave-runtime "$destination/bin/octave-runtime-qt"
fi

private_dependency_args=(
  --private-dependency-prefix "$arpack_prefix"
)
if [[ "$openblas_prefix_explicit" -eq 1 ]]; then
  private_dependency_args+=(
    --private-dependency-prefix "$openblas_prefix"
    --forbidden-prefix "$openblas_prefix"
    --openblas-provenance-file "$openblas_provenance_file"
  )
fi
python3 "$runtime_tool" prepare --runtime-root "$destination" --octave-version "$OCTAVE_VERSION" --source-url "$source_url" --source-archive "$source_archive" --source-sha256 "$source_sha256" --configured-prefix "$CONFIGURED_PREFIX" --deployment-target "$deployment_target" --configure-args-file "$build_dir/configure-args.txt" --arpack-provenance-file "$arpack_provenance_file" "${private_dependency_args[@]}" --octave-source-prefix "$source_dir" --forbidden-prefix "$source_dir" --forbidden-prefix "$build_dir" --forbidden-prefix "$CONFIGURED_PREFIX" --forbidden-prefix "$destination" --forbidden-prefix "${HOME:-}" --profile "$PROFILE" ${platform_plugin_arg:+"$platform_plugin_arg"}

if [[ "$validate" -eq 1 ]]; then
  python3 "$runtime_tool" verify --runtime-root "$destination" --octave-version "$OCTAVE_VERSION" --expected-profile "$PROFILE" --smoke
fi

printf 'runtime_root=%s\n' "$destination"
du -sh "$destination"
