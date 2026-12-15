#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 WORK_DIR" >&2
  exit 2
fi

readonly COSMOPOLITAN_VERSION="5.0.0"
readonly COSMOCC_ARCHIVE="cosmocc-${COSMOPOLITAN_VERSION}.zip"
readonly COSMOCC_SHA256="a452a98100902479a8f36eda9c2b5f99556784127799609b01bb4cffc345efe0"
readonly COSMOCC_URL="https://github.com/jart/cosmopolitan/releases/download/${COSMOPOLITAN_VERSION}/${COSMOCC_ARCHIVE}"
readonly ARPACK_VERSION="3.9.1"
readonly ARPACK_ARCHIVE="arpack-ng-${ARPACK_VERSION}.tar.gz"
readonly ARPACK_SHA256="f6641deb07fa69165b7815de9008af3ea47eb39b2bb97521fbf74c97aba6e844"
readonly ARPACK_URL="https://github.com/opencollab/arpack-ng/archive/refs/tags/${ARPACK_VERSION}.tar.gz"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/arch.sh"
work_dir="$(mkdir -p "$1" && cd "$1" && pwd)"
download_dir="$work_dir/download"
toolchain_dir="${COSMOCC_TOOLCHAIN_DIR:-$work_dir/cosmocc}"
source_dir="$work_dir/arpack-source"
translate_dir="$work_dir/arpack-f2c"
object_dir="$work_dir/arpack-objects"
target_prefix="$work_dir/target"
output_dir="$work_dir/out"
evidence_dir="$work_dir/evidence"

openblas_library="${COSMO_OPENBLAS_LIBRARY:-}"
f2c_root="${COSMO_F2C_ROOT:-}"
if [[ -z "$openblas_library" || -z "$f2c_root" ]]; then
  echo "COSMO_OPENBLAS_LIBRARY and COSMO_F2C_ROOT are required" >&2
  exit 2
fi

host_f2c="$f2c_root/host-bin/f2c"
f2c_include="$f2c_root/target/include"
libf2c="$f2c_root/target/lib/libf2c.a"

for command_name in ar awk cp curl file find grep nm python3 ranlib sed sha256sum sort tar; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "required command is missing: $command_name" >&2
    exit 1
  }
done
if [[ -z "${COSMOCC_TOOLCHAIN_DIR:-}" ]]; then
  command -v unzip >/dev/null 2>&1 || {
    echo "required command is missing: unzip" >&2
    exit 1
  }
fi

rm -rf "$download_dir" "$source_dir" "$translate_dir" "$object_dir" "$target_prefix" "$output_dir" "$evidence_dir"
if [[ -z "${COSMOCC_TOOLCHAIN_DIR:-}" ]]; then
  rm -rf "$toolchain_dir"
fi
mkdir -p "$download_dir" "$source_dir" "$translate_dir" "$object_dir" "$target_prefix/lib" "$output_dir" "$evidence_dir"

if [[ -z "${COSMOCC_TOOLCHAIN_DIR:-}" ]]; then
  cosmocc_archive="$download_dir/$COSMOCC_ARCHIVE"
  curl --fail --location --retry 5 --retry-all-errors --output "$cosmocc_archive" "$COSMOCC_URL"
  printf '%s  %s\n' "$COSMOCC_SHA256" "$cosmocc_archive" | sha256sum --check --strict
  mkdir -p "$toolchain_dir"
  unzip -q "$cosmocc_archive" -d "$toolchain_dir"
fi

compiler="$toolchain_dir/bin/${COSMO_COMPILER_PREFIX}-cc"
objcopy="$toolchain_dir/bin/${COSMO_BINUTILS_PREFIX}-objcopy"
for required_file in "$compiler" "$objcopy" "$openblas_library" "$host_f2c" "$f2c_include/f2c.h" "$libf2c"; do
  if [[ ! -e "$required_file" ]]; then
    echo "required Cosmopolitan/ARPACK input is missing: $required_file" >&2
    exit 1
  fi
done
chmod +x "$host_f2c"

(
  cd "$(dirname "$openblas_library")"
  sha256sum --check --strict "$(basename "$openblas_library").sha256"
)
(
  cd "$f2c_root"
  sha256sum --check --strict SHA256SUMS
)

arpack_archive="$download_dir/$ARPACK_ARCHIVE"
curl --fail --location --retry 5 --retry-all-errors --output "$arpack_archive" "$ARPACK_URL"
printf '%s  %s\n' "$ARPACK_SHA256" "$arpack_archive" | sha256sum --check --strict
tar -xzf "$arpack_archive" -C "$source_dir" --strip-components=1

cp "$source_dir/dbgini.f" "$source_dir/staini.f" "$translate_dir/"
cp "$source_dir/SRC/"*.f "$translate_dir/"
cp "$source_dir/SRC/"*.h "$translate_dir/"
for utility_source in icnteq.f icopy.f iset.f iswap.f ivout.f second_NONE.f svout.f smout.f dvout.f dmout.f cvout.f cmout.f zvout.f zmout.f; do
  cp "$source_dir/UTIL/$utility_source" "$translate_dir/"
done

normalization_log="$evidence_dir/arpack-f2c-normalization.txt"
python3 - "$translate_dir" > "$normalization_log" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
identifier_array = re.compile(r"\[([A-Za-z][A-Za-z0-9_]*)\]")
array_replacements = 0
aimag_replacements = 0

for path in sorted(root.glob("*.f")):
    output = []
    for line in path.read_text(encoding="utf-8").splitlines(keepends=True):
        if line and line[0] in "cC*!":
            output.append(line)
            continue

        line, count = identifier_array.subn(r"\1", line)
        array_replacements += count

        if path.name.lower().startswith("z"):
            line, count = re.subn(
                r"\baimag\b", "dimag", line, flags=re.IGNORECASE
            )
            aimag_replacements += count

        output.append(line)

    path.write_text("".join(output), encoding="utf-8")

def replace_once(filename, old, new):
    path = root / filename
    text = path.read_text(encoding="utf-8")
    count = text.count(old)
    if count != 1:
        raise SystemExit(
            f"{filename}: expected one f2c compatibility expression, found {count}"
        )
    path.write_text(text.replace(old, new), encoding="utf-8")

replace_once(
    "znaitr.f",
    "cmplx(betaj, rzero, Kind=Kind(0d0))",
    "dcmplx(betaj, rzero)",
)
replace_once(
    "znaup2.f",
    "cmplx (rnorm,rzero,Kind=Kind(0d0))",
    "dcmplx (rnorm,rzero)",
)
replace_once(
    "znapps.f",
    "cmplx( dble( h(j+1,j) ), rzero, Kind=Kind(0d0) )",
    "dcmplx( dble( h(j+1,j) ), rzero )",
)

if array_replacements != 150:
    raise SystemExit(
        f"expected 150 scalar array-constructor rewrites, found {array_replacements}"
    )
if aimag_replacements != 30:
    raise SystemExit(
        f"expected 30 AIMAG-to-DIMAG rewrites, found {aimag_replacements}"
    )

for path in sorted(root.glob("*.f")):
    for line_number, line in enumerate(
        path.read_text(encoding="utf-8").splitlines(), start=1
    ):
        if line and line[0] in "cC*!":
            continue
        if identifier_array.search(line):
            raise SystemExit(
                f"{path.name}:{line_number}: unnormalized scalar array constructor"
            )
        if path.name.lower().startswith("z") and re.search(
            r"\baimag\b", line, flags=re.IGNORECASE
        ):
            raise SystemExit(f"{path.name}:{line_number}: unnormalized AIMAG")
        if "kind=kind(0d0)" in line.replace(" ", "").lower():
            raise SystemExit(
                f"{path.name}:{line_number}: unnormalized double-complex CMPLX"
            )

print(f"scalar_array_rewrites={array_replacements}")
print(f"aimag_rewrites={aimag_replacements}")
print("double_complex_cmplx_rewrites=3")
PY

mapfile -t fortran_sources < <(
  find "$translate_dir" -maxdepth 1 -type f -name '*.f' -printf '%f\n' | LC_ALL=C sort
)
if (( ${#fortran_sources[@]} != 84 )); then
  echo "expected 84 ARPACK Fortran sources, found ${#fortran_sources[@]}" >&2
  exit 1
fi
printf '%s\n' "${fortran_sources[@]}" > "$evidence_dir/arpack-fortran-sources.txt"

translation_log="$evidence_dir/arpack-f2c-translate.txt"
: > "$translation_log"
(
  cd "$translate_dir"
  for source in "${fortran_sources[@]}"; do
    printf 'translate=%s\n' "$source" >> "$translation_log"
    "$host_f2c" -R -Nn802 "$source" >> "$translation_log" 2>&1
  done
)

mapfile -t c_sources < <(
  find "$translate_dir" -maxdepth 1 -type f -name '*.c' -printf '%f\n' | LC_ALL=C sort
)
if (( ${#c_sources[@]} != ${#fortran_sources[@]} )); then
  echo "ARPACK f2c source count mismatch: ${#fortran_sources[@]} Fortran, ${#c_sources[@]} C" >&2
  exit 1
fi

for source in "${c_sources[@]}"; do
  object="$object_dir/${source%.c}.o"
  "$compiler" -O2 -g0 -fcommon -fno-strict-aliasing -I"$f2c_include" -c "$translate_dir/$source" -o "$object"
done

arpack_library="$target_prefix/lib/libarpack.a"
mapfile -t objects < <(
  find "$object_dir" -maxdepth 1 -type f -name '*.o' -print | LC_ALL=C sort
)
ar rcs "$arpack_library" "${objects[@]}"
ranlib "$arpack_library"

for required_symbol in dsaupd_ dseupd_ dnaupd_ dneupd_ znaupd_ zneupd_; do
  if ! nm -g --defined-only "$arpack_library" | grep -Eq "[[:space:]]${required_symbol}$"; then
    echo "ARPACK archive is missing required Octave symbol: $required_symbol" >&2
    exit 1
  fi
done

if nm -u "$arpack_library" | grep -Eq 'gfortran|quadmath'; then
  echo "ARPACK archive unexpectedly references a host Fortran runtime" >&2
  nm -u "$arpack_library" >&2
  exit 1
fi

linked_executable="$work_dir/arpack-probe.dbg"
ape_executable="$output_dir/arpack-probe.com"
"$compiler" -Os -mtiny "$script_dir/arpack_probe.c" "$arpack_library" "$openblas_library" "$libf2c" -lm -o "$linked_executable"
"$objcopy" -S -O binary "$linked_executable" "$ape_executable"
chmod +x "$ape_executable"

linux_output="$(cosmo_run_ape "$toolchain_dir" "$ape_executable")"
printf '%s\n' "$linux_output"
if [[ "$linux_output" != "COSMOPOLITAN_ARPACK=pass" ]]; then
  echo "unexpected ARPACK probe output: $linux_output" >&2
  exit 1
fi

sha256sum "$ape_executable" > "$output_dir/arpack-probe.com.sha256"
(
  cd "$target_prefix/lib"
  sha256sum libarpack.a > libarpack.a.sha256
)

integration_dir="$output_dir/integration"
mkdir -p "$integration_dir/lib"
cp "$arpack_library" "$integration_dir/lib/libarpack.a"
cp "$target_prefix/lib/libarpack.a.sha256" "$integration_dir/lib/libarpack.a.sha256"
(
  cd "$integration_dir"
  sha256sum lib/libarpack.a > SHA256SUMS
)

{
  printf 'cosmopolitan_version=%s\n' "$COSMOPOLITAN_VERSION"
  printf 'architecture=%s\n' "$COSMO_ARCH"
  printf 'arpack_version=%s\n' "$ARPACK_VERSION"
  printf 'arpack_source_sha256=%s\n' "$ARPACK_SHA256"
  printf 'arpack_library_sha256=%s\n' "$(sha256sum "$arpack_library" | awk '{print $1}')"
  printf 'openblas_library_sha256=%s\n' "$(sha256sum "$openblas_library" | awk '{print $1}')"
  printf 'libf2c_sha256=%s\n' "$(sha256sum "$libf2c" | awk '{print $1}')"
  printf 'translated_source_count=%s\n' "${#fortran_sources[@]}"
  printf 'compiler=%s\n' "$("$compiler" --version | sed -n '1p')"
  printf 'host_f2c=%s\n' "$("$host_f2c" 2>&1 </dev/null | sed -n '1p' || true)"
  printf 'f2c_flags=-R -Nn802\n'
  printf 'probe_sha256=%s\n' "$(sha256sum "$ape_executable" | awk '{print $1}')"
} > "$evidence_dir/arpack-probe.txt"

nm -u "$arpack_library" > "$evidence_dir/arpack-undefined-symbols.txt"
file "$arpack_library" "$linked_executable" "$ape_executable" > "$evidence_dir/arpack-file.txt"
printf '%s\n' "$linux_output" > "$evidence_dir/arpack-linux-run.txt"

cat "$evidence_dir/arpack-probe.txt"
cat "$evidence_dir/arpack-file.txt"
