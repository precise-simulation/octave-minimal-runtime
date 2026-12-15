#!/usr/bin/env bash

cosmo_arch="${COSMO_ARCH:-x86_64}"
case "$cosmo_arch" in
  x86_64|aarch64)
    ;;
  *)
    echo "unsupported Cosmopolitan architecture: $cosmo_arch (expected x86_64 or aarch64)" >&2
    return 2 2>/dev/null || exit 2
    ;;
esac

readonly COSMO_ARCH="$cosmo_arch"
readonly COSMO_COMPILER_PREFIX="${COSMO_ARCH}-unknown-cosmo"
readonly COSMO_BINUTILS_PREFIX="${COSMO_ARCH}-linux-cosmo"

case "$COSMO_ARCH" in
  x86_64)
    readonly COSMO_OPENBLAS_TARGET="GENERIC"
    readonly COSMO_OPENSSL_TARGET="linux-x86_64"
    COSMO_FFTW_CONFIGURE_ARGS=(--enable-sse2)
    ;;
  aarch64)
    readonly COSMO_OPENBLAS_TARGET="ARMV8"
    readonly COSMO_OPENSSL_TARGET="linux-aarch64"
    COSMO_FFTW_CONFIGURE_ARGS=()
    ;;
esac
readonly -a COSMO_FFTW_CONFIGURE_ARGS

cosmo_emit_image ()
{
  local objcopy="$1"
  local linked="$2"
  local output="$3"

  if [[ "$COSMO_ARCH" == aarch64 ]]; then
    "$objcopy" -S "$linked" "$output"
  else
    "$objcopy" -S -O binary "$linked" "$output"
  fi
  chmod +x "$output"
}

cosmo_run_ape ()
{
  local toolchain_dir="$1"
  local ape="$2"
  shift 2

  if [[ "$COSMO_ARCH" == aarch64 && "$(uname -s)" == Linux ]]; then
    local loader="${COSMO_APE_LOADER:-}"
    if [[ -z "$loader" ]]; then
      for candidate in \
          "$toolchain_dir/bin/ape-aarch64.elf" \
          "$toolchain_dir/bin/ape-arm64.elf" \
          "$toolchain_dir/bin/ape.elf"; do
        if [[ -x "$candidate" ]]; then
          loader="$candidate"
          break
        fi
      done
    fi
    if [[ ! -x "$loader" ]]; then
      echo "expected Cosmopolitan AArch64 APE loader is missing under $toolchain_dir/bin" >&2
      find "$toolchain_dir/bin" -maxdepth 1 -type f -name 'ape*' -print >&2 || true
      return 1
    fi
    "$loader" "$ape" "$@"
  else
    "$ape" "$@"
  fi
}
