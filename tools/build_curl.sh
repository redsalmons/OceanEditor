#!/usr/bin/env bash
# Builds static libcurl (SMTP / IMAP) for OceanDiary targets against the OpenSSL builds from build_openssl.sh.
# Usage: tools/build_curl.sh <macos|ios-device|ios-simulator-arm64|ios-simulator|android-arm64|android-arm|android-x86_64|linux-x86_64|linux-arm64|all-apple|all-android|all-linux|xcframeworks>
set -euo pipefail

CURL_VERSION="${CURL_VERSION:-8.17.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE="$ROOT/packages/oceandiary_core"
OUT_ROOT="$CORE/third_party/curl"
OPENSSL_ROOT="$CORE/third_party/openssl"
CACHE="$ROOT/tools/.cache"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || nproc)"
TARBALL="curl-$CURL_VERSION.tar.gz"
URL="https://curl.se/download/$TARBALL"
ASC_URL="$URL.asc"
# Daniel Stenberg's curl release signing key, as listed on https://curl.se/docs/verify.html. Releases are verified by
# detached signature (tarballs from curl.se carry no published checksums).
SIGNER_FPR="27EDEAF22F3ABCEB50DB9A125CC908FDB71E12C2"
KEY_URL="https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x$SIGNER_FPR"

fetch() {
  mkdir -p "$CACHE"
  if [ ! -f "$CACHE/$TARBALL" ]; then
    # curl.se occasionally stalls; resume partial downloads.
    for _ in 1 2 3 4 5; do curl -fsSL --retry 3 -C - "$URL" -o "$CACHE/$TARBALL" && break || sleep 2; done
  fi
  [ -f "$CACHE/$TARBALL" ] || { echo "could not download $URL" >&2; exit 1; }
  if [ ! -f "$CACHE/$TARBALL.asc" ]; then curl -fsSL "$ASC_URL" -o "$CACHE/$TARBALL.asc"; fi
  local gpg_home; gpg_home="$(mktemp -d)"; chmod 700 "$gpg_home"
  if ! GNUPGHOME="$gpg_home" gpg --batch --import <(curl -fsSL "$KEY_URL") >/dev/null 2>&1 \
     || ! GNUPGHOME="$gpg_home" gpg --batch --with-colons --fingerprint "$SIGNER_FPR" 2>/dev/null | grep -q "^fpr:::::::::$SIGNER_FPR:"; then
    rm -rf "$gpg_home"; echo "could not import curl release signing key $SIGNER_FPR" >&2; exit 1
  fi
  if ! GNUPGHOME="$gpg_home" gpg --batch --verify "$CACHE/$TARBALL.asc" "$CACHE/$TARBALL" >/dev/null 2>&1; then
    rm -rf "$gpg_home"; echo "curl release signature verification failed for $TARBALL" >&2; rm -f "$CACHE/$TARBALL"; exit 1
  fi
  rm -rf "$gpg_home"
}

# cmake_build <name> <openssl-dir> [extra cmake args...]
# pkg-config is pointed at an empty directory so the host's Homebrew packages (e.g. its OpenSSL headers, libssh2, ...) never leak
# their headers or libraries into a cross build; curl gets OpenSSL and zlib only.
cmake_build() {
  local name="$1" ossl="$2"; shift 2
  local empty_pc; empty_pc="$(mktemp -d)"
  local out="$OUT_ROOT/$name" src="$CACHE/build-curl-$name/curl-$CURL_VERSION"
  if [ -f "$out/lib/libcurl.a" ]; then echo "[skip] $name"; rm -rf "$empty_pc"; return; fi
  echo "[build] $name"
  rm -rf "$CACHE/build-curl-$name"; mkdir -p "$CACHE/build-curl-$name"
  tar -xzf "$CACHE/$TARBALL" -C "$CACHE/build-curl-$name"
  # curl 8.17.0's OpenSSL backend still reads ASN1_STRING fields directly. With OPENSSL_SUPPRESS_DEPRECATED (which
  # curl_setup.h defines unconditionally) those structs are opaque in OpenSSL 3.6, so the build fails. Make the
  # suppression opt-in through CMake (-DCURL_SUPPRESS_OPENSSL_DEPRECATED) and turn it off for our cross builds.
  # -i.bak works on both GNU (Linux) and BSD (macOS) sed; -i '' is BSD-only.
  sed -i.bak 's|#  define OPENSSL_SUPPRESS_DEPRECATED|#  ifndef CURL_SUPPRESS_OPENSSL_DEPRECATED\n#    define OPENSSL_SUPPRESS_DEPRECATED\n#  endif|' "$src/lib/curl_setup.h" && rm -f "$src/lib/curl_setup.h.bak"
  PKG_CONFIG_LIBDIR="$empty_pc" PKG_CONFIG_PATH="" cmake -S "$src" -B "$CACHE/build-curl-$name/b" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$out" \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_CURL_EXE=OFF -DBUILD_EXAMPLES=OFF -DBUILD_TESTING=OFF \
    -DUSE_NGHTTP2=OFF -DUSE_NGTCP2=OFF -DUSE_QUICHE=OFF -DUSE_ECH=OFF -DUSE_HTTPSRR=OFF -DUSE_SSLS_EXPORT=OFF \
    -DCURL_DISABLE_DICT=ON -DCURL_DISABLE_GOPHER=ON -DCURL_DISABLE_LDAP=ON -DCURL_DISABLE_LDAPS=ON \
    -DCURL_DISABLE_MQTT=ON -DCURL_DISABLE_NNTP=ON -DCURL_DISABLE_POP3=ON -DCURL_DISABLE_RTSP=ON \
    -DCURL_DISABLE_SMB=ON -DCURL_DISABLE_TELNET=ON -DCURL_DISABLE_TFTP=ON -DCURL_DISABLE_WEBSOCKETS=ON \
    -DUSE_LIBIDN2=OFF -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF -DCURL_USE_LIBSSH=OFF -DCURL_USE_GSASL=OFF -DCURL_USE_GSSAPI=OFF \
    -DUSE_APPLE_IDN=OFF -DCURL_USE_MBEDTLS=OFF -DCURL_USE_WOLFSSL=OFF -DCURL_USE_GNUTLS=OFF -DCURL_USE_RUSTLS=OFF \
    -DCURL_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$ossl" -DOPENSSL_USE_STATIC_LIBS=ON \
    -DCMAKE_C_FLAGS="-w" -DCURL_SUPPRESS_OPENSSL_DEPRECATED=OFF \
    -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DCURL_USE_PKGCONFIG=OFF \
    -DCMAKE_IGNORE_PATH="/opt/homebrew;/usr/local" -DCMAKE_SYSTEM_IGNORE_PATH="/opt/homebrew;/usr/local" "$@" >/dev/null
  cmake --build "$CACHE/build-curl-$name/b" -j"$JOBS"
  cmake --install "$CACHE/build-curl-$name/b" >/dev/null
  rm -rf "$CACHE/build-curl-$name" "$empty_pc"
  # Only the library, headers and pkg-config name are needed.
  rm -rf "$out/lib/pkgconfig" "$out/lib/cmake"
}

apple_cmake() {  # <sdk> <min> <arch> <name> <openssl-dir> [extra...]
  local sdk="$1" min="$2" arch="$3" name="$4" ossl="$5"; shift 5
  local xcrun_sdk; xcrun_sdk="$(xcrun --sdk "$sdk" --show-sdk-path)"
  cmake_build "$name" "$OPENSSL_ROOT/$ossl" \
    -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_OSX_SYSROOT="$xcrun_sdk" -DCMAKE_OSX_ARCHITECTURES="$arch" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$min" -DCMAKE_C_COMPILER="$(xcrun --sdk "$sdk" --find clang)" \
    -DCMAKE_CXX_COMPILER="$(xcrun --sdk "$sdk" --find clang++)" "$@"
}

# build_linux <arch>: native build on a matching-arch Linux runner. OpenSSL and zlib come from
# third_party (tools/build_openssl.sh + tools/build_zlib.sh) so the static libcurl carries no
# shared-library dependencies beyond libc/libm/libpthread.
build_linux() {
  cmake_build "linux-$1" "$OPENSSL_ROOT/linux-$1" \
    -DCMAKE_SYSTEM_NAME=Linux \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DOPENSSL_INCLUDE_DIR="$OPENSSL_ROOT/linux-$1/include" \
    -DOPENSSL_SSL_LIBRARY="$OPENSSL_ROOT/linux-$1/lib/libssl.a" \
    -DOPENSSL_CRYPTO_LIBRARY="$OPENSSL_ROOT/linux-$1/lib/libcrypto.a" \
    -DZLIB_INCLUDE_DIR="$ROOT/packages/oceandiary_core/third_party/zlib/linux-$1/include" \
    -DZLIB_LIBRARY="$ROOT/packages/oceandiary_core/third_party/zlib/linux-$1/lib/libz.a"
}

# name output openssl-dir  (positional after the cmake flags are consumed by apple_cmake's "$@")
build_macos() {
  apple_cmake macosx 11.0 arm64 macos-arm64 macos-arm64
  apple_cmake macosx 11.0 x86_64 macos-x86_64 macos-x86_64
  local u="$OUT_ROOT/macos"
  if [ ! -f "$u/lib/libcurl.a" ]; then
    mkdir -p "$u/lib"; cp -R "$OUT_ROOT/macos-arm64/include" "$u/include"
    lipo -create "$OUT_ROOT/macos-arm64/lib/libcurl.a" "$OUT_ROOT/macos-x86_64/lib/libcurl.a" -output "$u/lib/libcurl.a"
  fi
}

# HAVE_PIPE2=0: recent SDKs export pipe2 in libSystem.tbd so check_function_exists passes, but unistd.h
# declares it only for macOS (not iOS) — the compile then dies on -Werror-implicit-function-declaration.
build_ios_device() { apple_cmake iphoneos 13.0 arm64 ios-device ios-device -DHAVE_PIPE2=0; }
build_ios_simulator() { apple_cmake iphonesimulator 13.0 arm64 ios-simulator-arm64 ios-simulator-arm64 -DHAVE_PIPE2=0; }

android_env() {
  : "${ANDROID_NDK_ROOT:=${ANDROID_NDK_HOME:-}}"
  [ -n "$ANDROID_NDK_ROOT" ] || { echo "ANDROID_NDK_ROOT is not set" >&2; exit 1; }
  export ANDROID_NDK_ROOT
  local host; host="$(uname -s | tr 'A-Z' 'a-z')-x86_64"
  [ -d "$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/$host" ] || host="darwin-x86_64"
  export PATH="$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/$host/bin:$PATH"
}

# build_android <abi> <triple> <min-api> <ndk-arch>
build_android() {
  android_env
  local abi="$1" triple="$2" api="$3" arch="$4" ossl_dir
  case "$abi" in arm64-v8a) ossl_dir=android-arm64 ;; armeabi-v7a) ossl_dir=android-arm ;; x86_64) ossl_dir=android-x86_64 ;; *) echo "unsupported abi $abi" >&2; exit 2 ;; esac
  # Cross builds cannot see host paths through find_*; hand FindOpenSSL the exact files.
  cmake_build "android-$abi" "$OPENSSL_ROOT/$ossl_dir" \
    -DOPENSSL_INCLUDE_DIR="$OPENSSL_ROOT/$ossl_dir/include" \
    -DOPENSSL_SSL_LIBRARY="$OPENSSL_ROOT/$ossl_dir/lib/libssl.a" \
    -DOPENSSL_CRYPTO_LIBRARY="$OPENSSL_ROOT/$ossl_dir/lib/libcrypto.a" \
    -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_ROOT/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI="$abi" -DANDROID_PLATFORM="android-$api" -DANDROID_STL=c++_static \
    -DCMAKE_ANDROID_ARCH_ABI="$arch" -DCMAKE_ANDROID_NDK="$ANDROID_NDK_ROOT"
}

make_xcframeworks() {
  local ios_out="$CORE/ios/Frameworks/CURL.xcframework" mac_out="$CORE/macos/Frameworks/CURL.xcframework"
  rm -rf "$ios_out" "$mac_out"; mkdir -p "$CORE/ios/Frameworks" "$CORE/macos/Frameworks"
  xcodebuild -create-xcframework \
    -library "$OUT_ROOT/ios-device/lib/libcurl.a" -headers "$OUT_ROOT/ios-device/include" \
    -library "$OUT_ROOT/ios-simulator-arm64/lib/libcurl.a" -headers "$OUT_ROOT/ios-simulator-arm64/include" \
    -output "$ios_out"
  # macOS links the system libcurl; only package a vendored CURL.xcframework when the macOS builds exist.
  if [ -f "$OUT_ROOT/macos/lib/libcurl.a" ]; then
    xcodebuild -create-xcframework -library "$OUT_ROOT/macos/lib/libcurl.a" -headers "$OUT_ROOT/macos/include" -output "$mac_out"
  fi
  make_ios_deps_xcframework
}

# Xcode copies headers into a pod's intermediate Headers dir from only one vendored xcframework, so the iOS pod
# gets a single framework that merges OpenSSL (crypto+ssl) and curl per slice.
make_ios_deps_xcframework() {
  local deps_out="$CORE/ios/Frameworks/OceanDeps.xcframework" tmp; tmp="$(mktemp -d)"
  local slice ossl curl_headers
  for slice in ios-device ios-simulator-arm64; do
    mkdir -p "$tmp/$slice/Headers"
    cp -R "$OPENSSL_ROOT/$slice/include/openssl" "$tmp/$slice/Headers/"
    cp -R "$OUT_ROOT/$slice/include/curl" "$tmp/$slice/Headers/"
    libtool -static -o "$tmp/$slice/liboceandeps.a" \
      "$OPENSSL_ROOT/$slice/lib/libcrypto.a" "$OPENSSL_ROOT/$slice/lib/libssl.a" "$OUT_ROOT/$slice/lib/libcurl.a"
  done
  rm -rf "$deps_out"; mkdir -p "$CORE/ios/Frameworks"
  xcodebuild -create-xcframework \
    -library "$tmp/ios-device/liboceandeps.a" -headers "$tmp/ios-device/Headers" \
    -library "$tmp/ios-simulator-arm64/liboceandeps.a" -headers "$tmp/ios-simulator-arm64/Headers" \
    -output "$deps_out"
  rm -rf "$tmp"
}

case "${1:-}" in
  macos) fetch; build_macos ;;
  ios-device) fetch; build_ios_device ;;
  ios-simulator-arm64) fetch; build_ios_simulator ;;
  ios-simulator) fetch; build_ios_device; build_ios_simulator ;;
  android-arm64) fetch; build_android arm64-v8a aarch64-linux-android 24 aarch64 ;;
  android-arm) fetch; build_android armeabi-v7a armv7a-linux-androideabi 24 arm ;;
  android-x86_64) fetch; build_android x86_64 x86_64-linux-android 24 x86_64 ;;
  linux-x86_64) fetch; "$ROOT/tools/build_zlib.sh" linux-x86_64; build_linux x86_64 ;;
  linux-arm64) fetch; "$ROOT/tools/build_zlib.sh" linux-arm64; build_linux arm64 ;;
  all-linux) fetch; "$ROOT/tools/build_zlib.sh" all-linux; build_linux x86_64; build_linux arm64 ;;
  all-apple) fetch; build_macos; build_ios_device; build_ios_simulator ;;
  xcframeworks) make_xcframeworks ;;
  all-android) fetch; build_android arm64-v8a aarch64-linux-android 24 aarch64; build_android armeabi-v7a armv7a-linux-androideabi 24 arm; build_android x86_64 x86_64-linux-android 24 x86_64 ;;
  *) echo "usage: $0 <macos|ios-device|ios-simulator-arm64|ios-simulator|android-arm64|android-arm|android-x86_64|linux-x86_64|linux-arm64|all-apple|all-android|all-linux|xcframeworks>" >&2; exit 2 ;;
esac
