#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: build_curl_windows_schannel.sh \
  --source-dir DIR --build-dir DIR --prefix DIR [--jobs N]

Build a shared, minimal libcurl for the Windows Octave source-build lane.
The script must run inside the pinned GNU Octave/MSYS2 toolchain environment.
Only FILE, HTTP and HTTPS are retained; TLS is provided by Windows Schannel.
EOF
}

source_dir=""
build_dir=""
prefix=""
jobs="${NUMBER_OF_PROCESSORS:-2}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source-dir) source_dir="$2"; shift 2 ;;
    --build-dir) build_dir="$2"; shift 2 ;;
    --prefix) prefix="$2"; shift 2 ;;
    --jobs) jobs="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'error: unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

for required in source_dir build_dir prefix; do
  if [[ -z "${!required}" ]]; then
    printf 'error: --%s is required\n' "${required//_/-}" >&2
    exit 2
  fi
done

for tool in cmake make gcc objdump; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf 'error: required tool is unavailable: %s\n' "$tool" >&2
    exit 1
  fi
done

source_dir="$(cd "$source_dir" && pwd -P)"
build_dir="$(mkdir -p "$build_dir" && cd "$build_dir" && pwd -P)"
prefix="$(mkdir -p "$prefix" && cd "$prefix" && pwd -P)"
rm -rf "$build_dir"/* "$prefix"/*

export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1780272000}"
export TZ=UTC
export LC_ALL=C
export LANG=C

native_source_dir="$(cygpath -am "$source_dir")"
native_build_dir="$(cygpath -am "$build_dir")"
native_mingw_prefix="$(cygpath -am /mingw64)"
native_usr_prefix="$(cygpath -am /usr)"
common_flags="-O2 -g0"
for map_kind in file macro debug; do
  common_flags+=" -f${map_kind}-prefix-map=$source_dir=/usr/src/curl"
  common_flags+=" -f${map_kind}-prefix-map=$native_source_dir=/usr/src/curl"
  common_flags+=" -f${map_kind}-prefix-map=$build_dir=/usr/src/curl-build"
  common_flags+=" -f${map_kind}-prefix-map=$native_build_dir=/usr/src/curl-build"
  common_flags+=" -f${map_kind}-prefix-map=$native_mingw_prefix=/mingw64"
  common_flags+=" -f${map_kind}-prefix-map=$native_usr_prefix=/usr"
done

cmake -S "$source_dir" -B "$build_dir" -G "MSYS Makefiles" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$prefix" \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_C_COMPILER=/mingw64/bin/gcc.exe \
  -DCMAKE_C_FLAGS="$common_flags" \
  -DCMAKE_SHARED_LINKER_FLAGS="-Wl,--no-insert-timestamp" \
  -DBUILD_SHARED_LIBS=ON \
  -DBUILD_STATIC_LIBS=OFF \
  -DBUILD_CURL_EXE=OFF \
  -DBUILD_EXAMPLES=OFF \
  -DBUILD_TESTING=OFF \
  -DBUILD_LIBCURL_DOCS=OFF \
  -DBUILD_MISC_DOCS=OFF \
  -DENABLE_CURL_MANUAL=OFF \
  -DCURL_USE_CMAKECONFIG=OFF \
  -DCURL_USE_PKGCONFIG=OFF \
  -DCURL_ENABLE_SSL=ON \
  -DCURL_USE_SCHANNEL=ON \
  -DCURL_USE_OPENSSL=OFF \
  -DCURL_USE_GNUTLS=OFF \
  -DCURL_USE_MBEDTLS=OFF \
  -DCURL_USE_WOLFSSL=OFF \
  -DCURL_USE_RUSTLS=OFF \
  -DCURL_ZLIB=OFF \
  -DCURL_BROTLI=OFF \
  -DCURL_ZSTD=OFF \
  -DCURL_USE_LIBPSL=OFF \
  -DCURL_USE_LIBSSH2=OFF \
  -DCURL_USE_LIBSSH=OFF \
  -DUSE_LIBIDN2=OFF \
  -DUSE_WIN32_IDN=OFF \
  -DUSE_NGHTTP2=OFF \
  -DUSE_NGTCP2=OFF \
  -DUSE_QUICHE=OFF \
  -DCURL_DISABLE_IPFS=ON \
  -DCURL_DISABLE_WEBSOCKETS=ON \
  -DCURL_DISABLE_DOH=ON \
  -DCURL_DISABLE_ALTSVC=ON \
  -DCURL_DISABLE_HSTS=ON \
  -DCURL_DISABLE_KERBEROS_AUTH=ON \
  -DCURL_DISABLE_NEGOTIATE_AUTH=ON \
  -DCURL_DISABLE_FTP=ON \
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
  -DCURL_DISABLE_PROXY=OFF \
  -DCURL_DISABLE_FILE=OFF \
  -DCURL_DISABLE_HTTP=OFF

cmake --build "$build_dir" --parallel "$jobs"
cmake --install "$build_dir"

mapfile -t curl_dlls < <(find "$prefix/bin" -maxdepth 1 -type f -iname 'libcurl*.dll' -print | sort)
if [[ ${#curl_dlls[@]} -ne 1 ]]; then
  printf 'error: expected exactly one shared libcurl DLL below %s/bin, found %d\n' "$prefix" "${#curl_dlls[@]}" >&2
  exit 1
fi
curl_dll="${curl_dlls[0]}"
curl_import_lib="$prefix/lib/libcurl.dll.a"
if [[ ! -f "$curl_import_lib" ]]; then
  printf 'error: shared libcurl import library is missing: %s\n' "$curl_import_lib" >&2
  exit 1
fi

# curl's CMake build installs the MinGW import library but no libtool archive.
# GNU Octave is built with libtool.  Without a private libcurl.la, libtool sees
# -L$prefix/lib -lcurl, finds no .la there, later discovers the stock
# /mingw64/lib/libcurl.la, and silently expands the GnuTLS/SSH/IDN provider even
# though configure correctly selected the private prefix.  Install minimal
# metadata for the already-linked shared DLL so libtool stops at this prefix.
# No dependency_libs are required when consumers link through the DLL import
# library; the Windows system dependencies are resolved by libcurl.dll itself.
cat > "$prefix/lib/libcurl.la" <<EOF
# libcurl.la - private FEATool Schannel libtool metadata
# Generated by libtool (GNU libtool) for the FEATool Windows source-build lane
dlname='../bin/$(basename "$curl_dll")'
library_names='$(basename "$curl_import_lib")'
old_library=''
inherited_linker_flags=''
dependency_libs=''
weak_library_names=''
current=0
age=0
revision=0
installed=yes
shouldnotlink=no
dlopen=''
dlpreopen=''
libdir='$prefix/lib'
EOF

if [[ ! -f "$prefix/lib/pkgconfig/libcurl.pc" ]]; then
  printf 'error: libcurl pkg-config metadata is missing below %s\n' "$prefix" >&2
  exit 1
fi
if [[ ! -x "$prefix/bin/curl-config" ]]; then
  printf 'error: installed curl-config is missing or not executable below %s/bin\n' "$prefix" >&2
  exit 1
fi

imports="$(objdump -p "$curl_dll" | sed -n 's/^[[:space:]]*DLL Name:[[:space:]]*//p' | tr '[:upper:]' '[:lower:]')"
for forbidden in libgnutls libssh libidn2 libbrotli libzstd libssl libcrypto; do
  if grep -q "$forbidden" <<<"$imports"; then
    printf 'error: Schannel libcurl unexpectedly imports %s\n' "$forbidden" >&2
    exit 1
  fi
done
if ! grep -Eq '(^|[[:space:]])(secur32|crypt32|bcrypt)\.dll($|[[:space:]])' <<<"$imports"; then
  printf 'error: Schannel libcurl does not import an expected Windows TLS system library\n' >&2
  exit 1
fi

ssl_backends="$($prefix/bin/curl-config --ssl-backends | tr -d '\r')"
if [[ "$ssl_backends" != "Schannel" ]]; then
  printf 'error: expected Schannel as the sole libcurl TLS backend, got: %s\n' "$ssl_backends" >&2
  exit 1
fi
protocols="$($prefix/bin/curl-config --protocols | tr '[:lower:]' '[:upper:]' | sort | tr '\n' ' ' | sed 's/ $//')"
if [[ "$protocols" != "FILE HTTP HTTPS" ]]; then
  printf 'error: expected exactly FILE HTTP HTTPS protocols, got: %s\n' "$protocols" >&2
  exit 1
fi
features="$($prefix/bin/curl-config --features | tr '[:upper:]' '[:lower:]')"
for forbidden_feature in alt-svc brotli gss-api hsts http2 http3 idn kerberos libz psl spnego zstd; do
  if grep -qx "$forbidden_feature" <<<"$features"; then
    printf 'error: disabled curl feature is unexpectedly enabled: %s\n' "$forbidden_feature" >&2
    exit 1
  fi
done
if ! grep -qx 'ssl' <<<"$features"; then
  printf 'error: Schannel libcurl does not advertise SSL support\n' >&2
  exit 1
fi

printf 'curl_prefix=%s\n' "$prefix"
printf 'curl_dll=%s\n' "$curl_dll"
printf 'curl_tls_backend=schannel\n'
printf 'curl_protocols=FILE,HTTP,HTTPS\n'
