#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 WORK_DIR" >&2
  exit 2
fi

readonly EXPECTED_SUITESPARSE_VERSION="7.14.1"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/arch.sh"
repo_root="$(cd "$script_dir/../.." && pwd)"
lock_file="$repo_root/util/manylinux-deps.lock"
work_dir="$(mkdir -p "$1" && cd "$1" && pwd)"
download_dir="$work_dir/download"
toolchain_dir="$work_dir/cosmocc"
source_dir="$work_dir/suitesparse-source"
build_dir="$work_dir/suitesparse-build"
output_dir="$work_dir/out"
evidence_dir="$work_dir/evidence"
integration_dir="$output_dir/integration/suitesparse"
integration_include_dir="$integration_dir/include"
integration_lib_dir="$integration_dir/lib"

for command_name in awk cmake cp curl file find sha256sum sort tar xargs; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "required command is missing: $command_name" >&2
    exit 1
  }
done

compiler="$toolchain_dir/bin/${COSMO_COMPILER_PREFIX}-cc"
cxx_compiler="$toolchain_dir/bin/${COSMO_COMPILER_PREFIX}-c++"
objcopy="$toolchain_dir/bin/${COSMO_BINUTILS_PREFIX}-objcopy"
for required_file in "$compiler" "$cxx_compiler" "$objcopy"; do
  if [[ ! -x "$required_file" ]]; then
    echo "expected Cosmopolitan toolchain executable is missing: $required_file" >&2
    exit 1
  fi
done

openblas_library="$(find "$work_dir/openblas-source" -maxdepth 2 -type f -name 'libopenblas*.a' -print -quit)"
if [[ -z "$openblas_library" || ! -f "$openblas_library" ]]; then
  echo "expected Cosmopolitan OpenBLAS archive is missing under $work_dir/openblas-source" >&2
  exit 1
fi

lock_line="$(
  awk -F '\t' '
    $1 == "suitesparse" { print; count += 1 }
    END { if (count != 1) exit 1 }
  ' "$lock_file"
)"
IFS=$'\t' read -r dependency_name dependency_version dependency_archive dependency_sha256 dependency_url <<<"$lock_line"
if [[ "$dependency_name" != suitesparse || "$dependency_version" != "$EXPECTED_SUITESPARSE_VERSION" ]]; then
  echo "expected suitesparse $EXPECTED_SUITESPARSE_VERSION in $lock_file" >&2
  exit 1
fi

rm -rf "$source_dir" "$build_dir" "$integration_dir"
mkdir -p "$download_dir" "$output_dir" "$evidence_dir" \
  "$source_dir" "$build_dir" "$integration_include_dir" "$integration_lib_dir"

suitesparse_archive="$download_dir/$dependency_archive"
curl --fail --location --retry 5 --retry-all-errors --output "$suitesparse_archive" "$dependency_url"
printf '%s  %s\n' "$dependency_sha256" "$suitesparse_archive" | sha256sum --check --strict
tar -xzf "$suitesparse_archive" -C "$source_dir" --strip-components=1

export LC_ALL=C
export SOURCE_DATE_EPOCH=0

cmake_args=(
  -S "$source_dir"
  -B "$build_dir"
  -DCMAKE_BUILD_TYPE=Release
  "-DCMAKE_C_COMPILER=$compiler"
  "-DCMAKE_CXX_COMPILER=$cxx_compiler"
  -DCMAKE_POSITION_INDEPENDENT_CODE=OFF
  -DBUILD_SHARED_LIBS=OFF
  -DBUILD_STATIC_LIBS=ON
  -DSUITESPARSE_ENABLE_PROJECTS=umfpack
  -DUMFPACK_USE_CHOLMOD=OFF
  -DSUITESPARSE_USE_FORTRAN=OFF
  -DSUITESPARSE_USE_CUDA=OFF
  -DSUITESPARSE_USE_OPENMP=OFF
  -DSUITESPARSE_USE_PYTHON=OFF
  -DSUITESPARSE_USE_64BIT_BLAS=OFF
  -DSUITESPARSE_USE_STRICT=ON
  -DSUITESPARSE_DEMOS=OFF
  -DBLA_STATIC=ON
  -DBLA_VENDOR=OpenBLAS
  "-DBLAS_LIBRARIES=$openblas_library"
  "-DBLAS_INCLUDE_DIRS=$work_dir/openblas-source"
)

cmake "${cmake_args[@]}" | tee "$evidence_dir/suitesparse-configure.txt"
cmake --build "$build_dir" --target UMFPACK_static --parallel | tee "$evidence_dir/suitesparse-build.txt"

umfpack_library="$(find "$build_dir" -type f -name 'libumfpack.a' -print -quit)"
amd_library="$(find "$build_dir" -type f -name 'libamd.a' -print -quit)"
config_library="$(find "$build_dir" -type f -name 'libsuitesparseconfig.a' -print -quit)"
for required_library in "$umfpack_library" "$amd_library" "$config_library"; do
  if [[ -z "$required_library" || ! -f "$required_library" ]]; then
    echo "expected SuiteSparse static library is missing: ${required_library:-<unset>}" >&2
    exit 1
  fi
done

cp "$umfpack_library" "$integration_lib_dir/libumfpack.a"
cp "$amd_library" "$integration_lib_dir/libamd.a"
cp "$config_library" "$integration_lib_dir/libsuitesparseconfig.a"
cp "$source_dir/UMFPACK/Include/"*.h "$integration_include_dir/"
cp "$source_dir/AMD/Include/"*.h "$integration_include_dir/"
cp "$source_dir/SuiteSparse_config/"*.h "$integration_include_dir/"
(
  cd "$integration_dir"
  find include lib -type f -print0 \
    | sort -z \
    | xargs -0 sha256sum > SHA256SUMS
  sha256sum --check --strict SHA256SUMS
)

linked_executable="$work_dir/umfpack-probe.dbg"
ape_executable="$output_dir/umfpack-probe.com"
"$compiler" -Os -mtiny \
  -I"$source_dir/UMFPACK/Include" \
  -I"$source_dir/AMD/Include" \
  -I"$source_dir/SuiteSparse_config" \
  "$script_dir/umfpack_probe.c" \
  -Wl,--start-group \
  "$umfpack_library" "$amd_library" "$config_library" "$openblas_library" \
  -Wl,--end-group -lm \
  -o "$linked_executable"
"$objcopy" -S -O binary "$linked_executable" "$ape_executable"
chmod +x "$ape_executable"

linux_output="$(cosmo_run_ape "$toolchain_dir" "$ape_executable")"
printf '%s\n' "$linux_output"
if [[ "$linux_output" != "COSMOPOLITAN_UMFPACK=pass" ]]; then
  echo "unexpected UMFPACK probe output: $linux_output" >&2
  exit 1
fi

sha256sum "$ape_executable" > "$output_dir/umfpack-probe.com.sha256"

{
  printf 'name=%s\n' "$dependency_name"
  printf 'version=%s\n' "$dependency_version"
  printf 'architecture=%s\n' "$COSMO_ARCH"
  printf 'source_sha256=%s\n' "$dependency_sha256"
  printf 'source_url=%s\n' "$dependency_url"
  printf 'openblas_sha256=%s\n' "$(sha256sum "$openblas_library" | awk '{print $1}')"
  printf 'suitesparse_config_sha256=%s\n' "$(sha256sum "$config_library" | awk '{print $1}')"
  printf 'amd_sha256=%s\n' "$(sha256sum "$amd_library" | awk '{print $1}')"
  printf 'umfpack_sha256=%s\n' "$(sha256sum "$umfpack_library" | awk '{print $1}')"
  printf 'integration_sha256s=%s\n' "$(sha256sum "$integration_dir/SHA256SUMS" | awk '{print $1}')"
  printf 'probe_sha256=%s\n' "$(sha256sum "$ape_executable" | awk '{print $1}')"
  printf 'compiler=%s\n' "$($compiler --version | sed -n '1p')"
  printf 'cmake=%s\n' "$(cmake --version | sed -n '1p')"
} > "$evidence_dir/suitesparse-probe.txt"

printf '%s\n' "${cmake_args[@]}" > "$evidence_dir/suitesparse-cmake-args.txt"
file "$config_library" "$amd_library" "$umfpack_library" "$ape_executable" \
  > "$evidence_dir/suitesparse-file.txt"
printf '%s\n' "$linux_output" > "$evidence_dir/suitesparse-linux-run.txt"

cat "$evidence_dir/suitesparse-probe.txt"
cat "$evidence_dir/suitesparse-file.txt"
