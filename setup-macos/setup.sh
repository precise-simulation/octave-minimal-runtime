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
if [[ "$(uname -s)" != Darwin ]]; then
  printf 'error: the minimal macOS runner supports macOS only\n' >&2
  exit 1
fi

machine="$(uname -m)"
case "$machine" in
  arm64) asset_arch=arm64 ;;
  x86_64) asset_arch=x64 ;;
  *)
    printf 'error: unsupported macOS runner architecture: %s\n' "$machine" >&2
    exit 1
    ;;
esac

product_version="$(sw_vers -productVersion)"
product_major="${product_version%%.*}"
if [[ ! "$product_major" =~ ^[0-9]+$ ]] || (( product_major < 15 )); then
  printf 'error: GNU Octave runtime requires macOS 15 or newer; found %s\n' "$product_version" >&2
  exit 1
fi

for required_var in RUNNER_TEMP GITHUB_ENV GITHUB_PATH GITHUB_OUTPUT; do
  if [[ -z "${!required_var:-}" ]]; then
    printf 'error: %s must be set\n' "$required_var" >&2
    exit 1
  fi
done
for command_name in curl gzip shasum tar; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    printf 'error: required runner command is unavailable: %s\n' "$command_name" >&2
    exit 1
  fi
done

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

download_dir="$RUNNER_TEMP/featool-octave-download"
runtime_root="$RUNNER_TEMP/featool-octave-runtime"
shim_dir="$RUNNER_TEMP/featool-octave-bin"
rm -rf "$download_dir" "$runtime_root" "$shim_dir"
mkdir -p "$download_dir" "$runtime_root" "$shim_dir"

verify_download() {
  local selected_asset="$1"
  local published_sha256 published_name extra actual_sha256 normalized_expected

  read -r published_sha256 published_name extra < "$download_dir/$selected_asset.sha256"
  published_name="${published_name#\*}"
  if [[ -n "${extra:-}" || ! "$published_sha256" =~ ^[A-Fa-f0-9]{64}$ || "$published_name" != "$selected_asset" ]]; then
    printf 'error: invalid checksum sidecar for %s\n' "$selected_asset" >&2
    exit 1
  fi
  actual_sha256="$(shasum -a 256 "$download_dir/$selected_asset" | awk '{print $1}')"
  if [[ "$actual_sha256" != "$(printf '%s' "$published_sha256" | tr '[:upper:]' '[:lower:]')" ]]; then
    printf 'error: published SHA-256 mismatch for %s\n' "$selected_asset" >&2
    exit 1
  fi
  if [[ -n "$expected_sha256" ]]; then
    normalized_expected="$(printf '%s' "$expected_sha256" | tr '[:upper:]' '[:lower:]')"
    if [[ "$actual_sha256" != "$normalized_expected" ]]; then
      printf 'error: archive SHA-256 mismatch for %s\n' "$selected_asset" >&2
      printf 'expected: %s\nactual:   %s\n' "$normalized_expected" "$actual_sha256" >&2
      exit 1
    fi
  fi
  printf '%s' "$actual_sha256"
}

runner_asset="featool-octave-runtime-macos-$asset_arch-headless-runner.tar.zst"
standard_asset="featool-octave-runtime-macos-$asset_arch-headless.tar.gz"
runner_archive="$download_dir/$runner_asset"
if command -v zstd >/dev/null 2>&1 && \
    curl --fail --location --retry 4 --output "$runner_archive" "$base_url/$runner_asset"; then
  asset="$runner_asset"
  curl --fail --location --retry 4 --output "$download_dir/$asset.sha256" "$base_url/$asset.sha256"
  actual_sha256="$(verify_download "$asset")"
  zstd -q -dc "$runner_archive" | tar -xf - -C "$runtime_root"
else
  rm -f "$runner_archive"
  asset="$standard_asset"
  printf 'Using gzip fallback for %s: %s\n' "$release" "$asset"
  curl --fail --location --retry 4 --output "$download_dir/$asset" "$base_url/$asset"
  curl --fail --location --retry 4 --output "$download_dir/$asset.sha256" "$base_url/$asset.sha256"
  actual_sha256="$(verify_download "$asset")"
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
unset OCTAVE_SITE_INITFILE OCTAVE_VERSION_INITFILE
unset DYLD_LIBRARY_PATH DYLD_FALLBACK_LIBRARY_PATH DYLD_FRAMEWORK_PATH DYLD_INSERT_LIBRARIES
exec "$runtime_root/bin/octave-cli" --no-window-system --no-init-all "$@"
EOF
chmod 0755 "$shim_dir/octave"
ln -s octave "$shim_dir/octave-cli"

printf 'FEATOOL_OCTAVE_RUNTIME=%s\n' "$runtime_root" >> "$GITHUB_ENV"
printf 'OCTAVE_HOME=%s\n' "$runtime_root" >> "$GITHUB_ENV"
printf 'OCTAVE_EXEC_HOME=%s\n' "$runtime_root" >> "$GITHUB_ENV"
printf '%s\n' "$shim_dir" >> "$GITHUB_PATH"
printf 'runtime-root=%s\n' "$runtime_root" >> "$GITHUB_OUTPUT"
printf 'asset=%s\n' "$asset" >> "$GITHUB_OUTPUT"
printf 'asset-sha256=%s\n' "$actual_sha256" >> "$GITHUB_OUTPUT"

FEATOOL_OCTAVE_RUNTIME="$runtime_root" \
  "$shim_dir/octave" --quiet --eval "disp(['GNU Octave ', OCTAVE_VERSION])"
