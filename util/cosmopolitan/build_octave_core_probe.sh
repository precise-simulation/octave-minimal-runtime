#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 WORK_DIR" >&2
  exit 2
fi

readonly OCTAVE_VERSION="11.3.0"
readonly OCTAVE_ARCHIVE="octave-${OCTAVE_VERSION}.tar.xz"
readonly OCTAVE_SHA256="2b80f3149b2de6d1f4f2fcb4fe6515a17eb363b52111bf57b90f37bf6f5e12e1"
readonly OCTAVE_URL="https://ftpmirror.gnu.org/octave/${OCTAVE_ARCHIVE}"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
lock_file="$repo_root/util/manylinux-deps.lock"
work_dir="$(mkdir -p "$1" && cd "$1" && pwd)"
deps_dir="$work_dir/deps"
f2c_dir="$work_dir/f2c"
download_dir="$work_dir/download"
pcre_source_dir="$work_dir/pcre2-source"
pcre_build_dir="$work_dir/pcre2-build"
pcre_prefix="$work_dir/pcre2-prefix"
octave_source_dir="$work_dir/octave-source"
octave_build_dir="$work_dir/octave-build"
output_dir="$work_dir/out"
evidence_dir="$work_dir/evidence"

for command_name in awk curl file find make python3 sha256sum tar; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "required command is missing: $command_name" >&2
    exit 1
  }
done

rm -rf "$deps_dir" "$f2c_dir" "$download_dir" "$pcre_source_dir" \
  "$pcre_build_dir" "$pcre_prefix" "$octave_source_dir" \
  "$octave_build_dir" "$output_dir" "$evidence_dir"
mkdir -p "$download_dir" "$output_dir" "$evidence_dir"

# Reuse the already qualified OpenBLAS build procedure.  It also bootstraps the
# pinned Cosmopolitan toolchain under deps/cosmocc.
bash "$script_dir/build_openblas_probe.sh" "$deps_dir" \
  > >(tee "$evidence_dir/openblas-build.txt") 2>&1

toolchain_dir="$deps_dir/cosmocc"
compiler="$toolchain_dir/bin/x86_64-unknown-cosmo-cc"
cxx_compiler="$toolchain_dir/bin/x86_64-unknown-cosmo-c++"
objcopy="$toolchain_dir/bin/x86_64-linux-cosmo-objcopy"
openblas_library="$(find "$deps_dir/openblas-source" -maxdepth 2 -type f -name 'libopenblas*.a' -print -quit)"
for required_file in "$compiler" "$cxx_compiler" "$objcopy" "$openblas_library"; do
  if [[ ! -e "$required_file" ]]; then
    echo "required Cosmopolitan/OpenBLAS artifact is missing: $required_file" >&2
    exit 1
  fi
done

# Build the proven host-f2c/target-libf2c path without downloading a second
# copy of the 420 MB Cosmopolitan toolchain.
COSMOCC_TOOLCHAIN_DIR="$toolchain_dir" \
  bash "$script_dir/build_f2c_probe.sh" "$f2c_dir" \
  > >(tee "$evidence_dir/f2c-build.txt") 2>&1

fort77="$f2c_dir/host-bin/fort77"
host_f2c="$f2c_dir/host-bin/f2c"
libf2c="$f2c_dir/target/lib/libf2c.a"
libf2c_include="$f2c_dir/target/include"
for required_file in "$fort77" "$host_f2c" "$libf2c" "$libf2c_include/f2c.h"; do
  if [[ ! -e "$required_file" ]]; then
    echo "required f2c artifact is missing: $required_file" >&2
    exit 1
  fi
done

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
    | tee "$evidence_dir/pcre2-configure.txt"
  make -j2 | tee "$evidence_dir/pcre2-build.txt"
  make install | tee "$evidence_dir/pcre2-install.txt"
)

pcre_library="$pcre_prefix/lib/libpcre2-8.a"
if [[ ! -f "$pcre_library" ]]; then
  echo "PCRE2 static library was not produced: $pcre_library" >&2
  exit 1
fi

octave_download="$download_dir/$OCTAVE_ARCHIVE"
curl --fail --location --retry 5 --retry-all-errors --output "$octave_download" "$OCTAVE_URL"
printf '%s  %s\n' "$OCTAVE_SHA256" "$octave_download" | sha256sum --check --strict
mkdir -p "$octave_source_dir" "$octave_build_dir"
tar -xJf "$octave_download" -C "$octave_source_dir" --strip-components=1

python3 - "$octave_source_dir/configure.ac" "$octave_source_dir/configure" <<'PY'
from pathlib import Path
import sys

configure_ac = Path(sys.argv[1])
configure = Path(sys.argv[2])

def replace_once(path, old, new, description):
    text = path.read_text(encoding="utf-8")
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"{path}: expected one {description}, found {count}")
    path.write_text(text.replace(old, new), encoding="utf-8")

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
PY

export PATH="$f2c_dir/host-bin:$PATH"
export CC="$compiler"
export CXX="$cxx_compiler"
export F77="$fort77"
export CPATH="$libf2c_include:$pcre_prefix/include${CPATH:+:$CPATH}"
export LIBRARY_PATH="$f2c_dir/target/lib:$pcre_prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
export CFLAGS="-O2 -g0"
export CXXFLAGS="-O2 -g0"
export FFLAGS="-O2"
export CPPFLAGS="-I$libf2c_include -I$pcre_prefix/include"
export LDFLAGS="-L$f2c_dir/target/lib -L$pcre_prefix/lib"
export BLAS_LIBS="$openblas_library"
export LAPACK_LIBS="$openblas_library"
export OCTAVE_CLI_LTLDFLAGS="-all-static"

configure_args=(
  --prefix=/opt/octave-cosmopolitan
  --disable-shared
  --enable-static
  --enable-link-all-dependencies
  --enable-fortran-calling-convention=f2c
  --disable-docs
  --disable-java
  --disable-openmp
  --disable-readline
  --disable-rapidjson
  --without-qt
  --without-opengl
  --without-fltk
  --without-qhull_r
  --without-z
  --without-bz2
  --without-hdf5
  --without-fftw3
  --without-fftw3f
  --without-glpk
  --without-curl
  --without-sndfile
  --without-portaudio
  --without-magick
  --without-wayland-client
  --without-freetype
  --without-fontconfig
  --without-qrupdate
  --without-suitesparseconfig
  --without-amd
  --without-camd
  --without-colamd
  --without-ccolamd
  --without-cholmod
  --without-spqr
  --without-cxsparse
  --without-umfpack
  --without-klu
  --without-sundials_nvecserial
  --without-sundials_ida
  --without-arpack
  "--with-pcre2=$pcre_library"
  "--with-pcre2-includedir=$pcre_prefix/include"
  "--with-pcre2-libdir=$pcre_prefix/lib"
  "--with-blas=$openblas_library"
  "--with-lapack=$openblas_library"
)
printf '%s\n' "${configure_args[@]}" > "$evidence_dir/octave-configure-args.txt"

(
  cd "$octave_build_dir"
  "$octave_source_dir/configure" "${configure_args[@]}" \
    | tee "$evidence_dir/octave-configure.txt"
)

make -C "$octave_build_dir" -j2 src/octave-cli \
  2>&1 | tee "$evidence_dir/octave-build.txt"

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
"$objcopy" -S -O binary "$linked_executable" "$ape_executable"
chmod +x "$ape_executable"

linux_output="$($ape_executable --quiet --no-history --eval 'disp(1+1)' 2>&1)"
printf '%s\n' "$linux_output"
if [[ "$(printf '%s\n' "$linux_output" | tail -n 1 | tr -d '\r')" != "2" ]]; then
  echo "unexpected octave-cli core probe output" >&2
  exit 1
fi

sha256sum "$ape_executable" > "$output_dir/octave-cli.com.sha256"

{
  printf 'octave_version=%s\n' "$OCTAVE_VERSION"
  printf 'octave_source_sha256=%s\n' "$OCTAVE_SHA256"
  printf 'pcre2_version=%s\n' "$pcre_version"
  printf 'pcre2_source_sha256=%s\n' "$pcre_sha256"
  printf 'pcre2_library_sha256=%s\n' "$(sha256sum "$pcre_library" | awk '{print $1}')"
  printf 'openblas_library_sha256=%s\n' "$(sha256sum "$openblas_library" | awk '{print $1}')"
  printf 'libf2c_sha256=%s\n' "$(sha256sum "$libf2c" | awk '{print $1}')"
  printf 'octave_cli_sha256=%s\n' "$(sha256sum "$ape_executable" | awk '{print $1}')"
  printf 'compiler=%s\n' "$($compiler --version | sed -n '1p')"
  printf 'cxx_compiler=%s\n' "$($cxx_compiler --version | sed -n '1p')"
  printf 'f77=%s\n' "$fort77"
} > "$evidence_dir/octave-core-probe.txt"

file "$linked_executable" "$ape_executable" > "$evidence_dir/octave-file.txt"
printf '%s\n' "$linux_output" > "$evidence_dir/octave-linux-run.txt"

cat "$evidence_dir/octave-core-probe.txt"
cat "$evidence_dir/octave-file.txt"
