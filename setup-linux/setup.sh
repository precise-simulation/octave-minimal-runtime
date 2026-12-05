#!/usr/bin/env bash
set -euo pipefail

release="${OCTAVE_RUNTIME_RELEASE:-latest}"
repository="${OCTAVE_RUNTIME_REPOSITORY:-precise-simulation/octave-minimal-runtime}"
expected_sha256="${OCTAVE_RUNTIME_EXPECTED_SHA256:-}"
download_base_url="${OCTAVE_RUNTIME_BASE_URL:-}"

if [[ "$release" != latest && ! "$release" =~ ^[A-Za-z0-9._-]+$ ]]; then
  printf 'error: invalid release tag: %s\n' "$release" >&2
  exit 1
fi
if [[ ! "$repository" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  printf 'error: invalid repository: %s\n' "$repository" >&2
  exit 1
fi
if [[ -n "$expected_sha256" && ! "$expected_sha256" =~ ^[A-Fa-f0-9]{64}$ ]]; then
  printf 'error: expected-sha256 must be a 64-character hexadecimal SHA-256\n' >&2
  exit 1
fi
if [[ "$(uname -s)" != Linux || "$(uname -m)" != x86_64 ]]; then
  printf 'error: the minimal runner currently supports Linux x86_64 only\n' >&2
  exit 1
fi
for command_name in curl getconf sha256sum tar; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    printf 'error: required runner command is unavailable: %s\n' "$command_name" >&2
    exit 1
  fi
done

glibc_line="$(getconf GNU_LIBC_VERSION 2>/dev/null || true)"
glibc_version="${glibc_line#glibc }"
if [[ ! "$glibc_version" =~ ^[0-9]+\.[0-9]+$ ]]; then
  printf 'error: could not determine glibc version\n' >&2
  exit 1
fi
glibc_major="${glibc_version%%.*}"
glibc_minor="${glibc_version#*.}"
if (( glibc_major < 2 || (glibc_major == 2 && glibc_minor < 35) )); then
  printf 'error: GNU Octave runtime requires glibc 2.35 or newer; found %s\n' "$glibc_version" >&2
  exit 1
fi

if [[ -n "$download_base_url" ]]; then
  if [[ ! "$download_base_url" =~ ^(https|file):// ]]; then
    printf 'error: download-base-url must use https:// or file://\n' >&2
    exit 1
  fi
  base_url="${download_base_url%/}"
else
  if [[ "$release" == latest ]]; then
    release_path='latest/download'
  else
    release_path="download/$release"
  fi
  base_url="https://github.com/$repository/releases/$release_path"
fi

download_dir="${RUNNER_TEMP:?RUNNER_TEMP must be set}/featool-octave-download"
runtime_root="$RUNNER_TEMP/featool-octave-runtime"
shim_dir="$RUNNER_TEMP/featool-octave-bin"
rm -rf "$download_dir" "$runtime_root" "$shim_dir"
mkdir -p "$download_dir" "$runtime_root" "$shim_dir"

verify_download() {
  local selected_asset="$1"
  (
    cd "$download_dir"
    sha256sum --check --strict "$selected_asset.sha256"
  )
  actual_line="$(sha256sum "$download_dir/$selected_asset")"
  actual_sha256="${actual_line%% *}"
  if [[ -n "$expected_sha256" && "${actual_sha256,,}" != "${expected_sha256,,}" ]]; then
    printf 'error: archive SHA-256 mismatch for %s\n' "$selected_asset" >&2
    printf 'expected: %s\nactual:   %s\n' "$expected_sha256" "$actual_sha256" >&2
    exit 1
  fi
}

runner_asset='featool-octave-runtime-linux-x64-headless-runner.tar.zst'
standard_asset='featool-octave-runtime-linux-x64-headless.tar.gz'
if command -v zstd >/dev/null 2>&1 && \
    curl --fail --location --retry 4 --output "$download_dir/$runner_asset" "$base_url/$runner_asset"; then
  asset="$runner_asset"
  curl --fail --location --retry 4 --output "$download_dir/$asset.sha256" "$base_url/$asset.sha256"
  verify_download "$asset"
  zstd -q -dc "$download_dir/$asset" | tar -xf - -C "$runtime_root"
else
  rm -f "$download_dir/$runner_asset"
  asset="$standard_asset"
  printf 'Using gzip fallback for %s: %s\n' "$release" "$asset"
  if ! command -v gzip >/dev/null 2>&1; then
    printf 'error: gzip is required when the zstd runner archive cannot be used\n' >&2
    exit 1
  fi
  curl --fail --location --retry 4 --output "$download_dir/$asset" "$base_url/$asset"
  curl --fail --location --retry 4 --output "$download_dir/$asset.sha256" "$base_url/$asset.sha256"
  verify_download "$asset"
  gzip -dc "$download_dir/$asset" | tar -xf - -C "$runtime_root"
fi

if [[ ! -x "$runtime_root/bin/octave-cli" || ! -f "$runtime_root/runtime-manifest.json" ]]; then
  printf 'error: extracted archive is not a valid minimal Octave runtime\n' >&2
  exit 1
fi

cat > "$shim_dir/octave" <<'EOF'
#!/bin/sh
set -eu
runtime_root="${FEATOOL_OCTAVE_RUNTIME:?FEATOOL_OCTAVE_RUNTIME must be set}"
export OCTAVE_HOME="$runtime_root"
export OCTAVE_EXEC_HOME="$runtime_root"
export PATH="$runtime_root/bin:$PATH"
unset OCTAVE_SITE_INITFILE OCTAVE_VERSION_INITFILE LD_LIBRARY_PATH LD_PRELOAD LD_AUDIT
if [ -z "${CURLOPT_CAINFO:-}" ] && [ -z "${CURLOPT_CAPATH:-}" ]; then
  for candidate in \
    /etc/ssl/certs/ca-certificates.crt \
    /etc/pki/tls/certs/ca-bundle.crt \
    /etc/ssl/ca-bundle.pem
  do
    if [ -r "$candidate" ]; then
      export CURLOPT_CAINFO="$candidate"
      break
    fi
  done
fi
exec "$runtime_root/bin/octave-cli" --no-window-system --no-init-all "$@"
EOF
chmod 0755 "$shim_dir/octave"
ln -s octave "$shim_dir/octave-cli"

printf 'FEATOOL_OCTAVE_RUNTIME=%s\n' "$runtime_root" >> "${GITHUB_ENV:?GITHUB_ENV must be set}"
printf 'OCTAVE_HOME=%s\n' "$runtime_root" >> "$GITHUB_ENV"
printf 'OCTAVE_EXEC_HOME=%s\n' "$runtime_root" >> "$GITHUB_ENV"
printf '%s\n' "$shim_dir" >> "${GITHUB_PATH:?GITHUB_PATH must be set}"
printf 'runtime-root=%s\n' "$runtime_root" >> "${GITHUB_OUTPUT:?GITHUB_OUTPUT must be set}"
printf 'asset=%s\n' "$asset" >> "$GITHUB_OUTPUT"
printf 'asset-sha256=%s\n' "$actual_sha256" >> "$GITHUB_OUTPUT"

FEATOOL_OCTAVE_RUNTIME="$runtime_root" \
  "$shim_dir/octave" --quiet --eval "disp(['GNU Octave ', OCTAVE_VERSION])"
