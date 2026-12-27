#!/usr/bin/env bash
# Builds static OpenSSL (libcrypto) for OceanDiary targets from the official source tarball.
# Usage: tools/build_openssl.sh <macos|ios-device|ios-simulator|android-arm64|android-arm|android-x86_64|linux-x86_64|linux-arm64|all-apple|all-android|all-linux|xcframeworks|libssl|libssl-linux|libssl-android>
set -euo pipefail

OPENSSL_VERSION="${OPENSSL_VERSION:-3.6.3}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE="$ROOT/packages/oceandiary_core"
OUT_ROOT="$CORE/third_party/openssl"
CACHE="$ROOT/tools/.cache"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || nproc)"
TARBALL="openssl-$OPENSSL_VERSION.tar.gz"
URL="https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/$TARBALL"
COMMON_OPTS=(no-shared no-tests no-apps no-docs no-ssl3 no-dtls no-comp no-engine no-legacy no-module no-afalgeng)

fetch() {
  mkdir -p "$CACHE"
  if [ ! -f "$CACHE/$TARBALL" ]; then
    curl -fL "$URL" -o "$CACHE/$TARBALL"
    curl -fL "$URL.sha256" -o "$CACHE/$TARBALL.sha256"
  fi
  local expected actual
  expected="$(awk '{print $1}' "$CACHE/$TARBALL.sha256")"
  if command -v sha256sum >/dev/null 2>&1; then actual="$(sha256sum "$CACHE/$TARBALL" | awk '{print $1}')"
  else actual="$(shasum -a 256 "$CACHE/$TARBALL" | awk '{print $1}')"; fi
  [ "$expected" = "$actual" ] || { echo "OpenSSL checksum mismatch" >&2; rm -f "$CACHE/$TARBALL"; exit 1; }
}

# build_one <name> <configure-target> [extra configure args...]  (env passed through)
build_one() {
  local name="$1" target="$2"; shift 2
  local out="$OUT_ROOT/$name" src="$CACHE/build-$name/openssl-$OPENSSL_VERSION"
  if [ -f "$out/lib/libcrypto.a" ]; then echo "[skip] $name"; return; fi
  echo "[build] $name ($target)"
  rm -rf "$CACHE/build-$name"; mkdir -p "$CACHE/build-$name"
  tar -xzf "$CACHE/$TARBALL" -C "$CACHE/build-$name"
  (cd "$src" && ./Configure "$target" "${COMMON_OPTS[@]}" --prefix="$out" --libdir=lib --openssldir="$out/ssl" "$@" >/dev/null \
     && make -j"$JOBS" build_libs >/dev/null && make install_dev >/dev/null)
  rm -rf "$CACHE/build-$name"
  rm -rf "$out/lib/pkgconfig" "$out/lib/cmake"
  # libssl.a is kept too: tools/build_curl.sh links libcurl against OpenSSL::SSL + OpenSSL::Crypto.
}

build_linux() { build_one "linux-$1" "$2"; }

build_macos() {
  build_one macos-arm64 darwin64-arm64-cc -mmacosx-version-min=11.0
  build_one macos-x86_64 darwin64-x86_64-cc -mmacosx-version-min=11.0
  local u="$OUT_ROOT/macos"
  if [ ! -f "$u/lib/libcrypto.a" ]; then
    mkdir -p "$u/lib"; cp -R "$OUT_ROOT/macos-arm64/include" "$u/include"
    lipo -create "$OUT_ROOT/macos-arm64/lib/libcrypto.a" "$OUT_ROOT/macos-x86_64/lib/libcrypto.a" -output "$u/lib/libcrypto.a"
  fi
}

build_ios_device() { build_one ios-device ios64-xcrun -miphoneos-version-min=13.0; }

build_ios_simulator() { build_one ios-simulator-arm64 iossimulator-arm64-xcrun -mios-simulator-version-min=13.0; }

android_env() {
  : "${ANDROID_NDK_ROOT:=${ANDROID_NDK_HOME:-}}"
  [ -n "$ANDROID_NDK_ROOT" ] || { echo "ANDROID_NDK_ROOT is not set" >&2; exit 1; }
  export ANDROID_NDK_ROOT
  local host; host="$(uname -s | tr 'A-Z' 'a-z')-x86_64"
  [ -d "$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/$host" ] || host="darwin-x86_64"
  export PATH="$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/$host/bin:$PATH"
}

build_android() { android_env; build_one "android-$1" "android-$2" -D__ANDROID_API__=24; }

# Installs libssl.a next to the existing libcrypto.a of an already-built target (used by tools/build_curl.sh).
libssl_one() {
  local name="$1" target="$2"; shift 2
  local out="$OUT_ROOT/$name" src="$CACHE/build-$name-libssl/openssl-$OPENSSL_VERSION"
  echo "[libssl] $name"
  rm -rf "$CACHE/build-$name-libssl"; mkdir -p "$CACHE/build-$name-libssl"
  tar -xzf "$CACHE/$TARBALL" -C "$CACHE/build-$name-libssl"
  (cd "$src" && ./Configure "$target" "${COMMON_OPTS[@]}" --prefix="$out" --libdir=lib --openssldir="$out/ssl" "$@" >/dev/null \
     && make -j"$JOBS" build_libs >/dev/null && make install_dev >/dev/null)
  rm -rf "$CACHE/build-$name-libssl"
  rm -rf "$out/lib/pkgconfig" "$out/lib/cmake"
}
libssl_all() {
  libssl_one macos-arm64 darwin64-arm64-cc -mmacosx-version-min=11.0
  libssl_one macos-x86_64 darwin64-x86_64-cc -mmacosx-version-min=11.0
  libssl_one ios-device ios64-xcrun -miphoneos-version-min=13.0
  libssl_one ios-simulator-arm64 iossimulator-arm64-xcrun -mios-simulator-version-min=13.0
}

make_xcframeworks() {
  # libssl.a sits next to libcrypto.a (tools/build_curl.sh links libcurl against OpenSSL::SSL + OpenSSL::Crypto).
  # An xcframework slice holds a single library, so merge both archives with libtool.
  local tmp; tmp="$(mktemp -d)"
  mkdir -p "$tmp/ios-device" "$tmp/ios-simulator" "$tmp/macos"
  libtool -static -o "$tmp/ios-device/libsslcrypto.a" "$OUT_ROOT/ios-device/lib/libcrypto.a" "$OUT_ROOT/ios-device/lib/libssl.a"
  libtool -static -o "$tmp/ios-simulator/libsslcrypto.a" "$OUT_ROOT/ios-simulator-arm64/lib/libcrypto.a" "$OUT_ROOT/ios-simulator-arm64/lib/libssl.a"
  lipo -create "$OUT_ROOT/macos-arm64/lib/libcrypto.a" "$OUT_ROOT/macos-x86_64/lib/libcrypto.a" -output "$tmp/macos/libcrypto.a"
  lipo -create "$OUT_ROOT/macos-arm64/lib/libssl.a" "$OUT_ROOT/macos-x86_64/lib/libssl.a" -output "$tmp/macos/libssl.a"
  libtool -static -o "$tmp/macos/libsslcrypto.a" "$tmp/macos/libcrypto.a" "$tmp/macos/libssl.a"
  local ios_out="$CORE/ios/Frameworks/OpenSSLCrypto.xcframework" mac_out="$CORE/macos/Frameworks/OpenSSLCrypto.xcframework"
  rm -rf "$ios_out" "$mac_out"; mkdir -p "$CORE/ios/Frameworks" "$CORE/macos/Frameworks"
  xcodebuild -create-xcframework \
    -library "$tmp/ios-device/libsslcrypto.a" -headers "$OUT_ROOT/ios-device/include" \
    -library "$tmp/ios-simulator/libsslcrypto.a" -headers "$OUT_ROOT/ios-simulator-arm64/include" \
    -output "$ios_out"
  xcodebuild -create-xcframework -library "$tmp/macos/libsslcrypto.a" -headers "$OUT_ROOT/macos/include" -output "$mac_out"
  rm -rf "$tmp"
}

case "${1:-}" in
  macos) fetch; build_macos ;;
  ios-device) fetch; build_ios_device ;;
  ios-simulator) fetch; build_ios_simulator ;;
  android-arm64) fetch; build_android arm64 arm64 ;;
  android-arm) fetch; build_android arm arm ;;
  android-x86_64) fetch; build_android x86_64 x86_64 ;;
  linux-x86_64) fetch; build_linux x86_64 linux-x86_64 ;;
  linux-arm64) fetch; build_linux arm64 linux-aarch64 ;;
  all-linux) fetch; build_linux x86_64 linux-x86_64; build_linux arm64 linux-aarch64 ;;
  all-apple) fetch; build_macos; build_ios_device; build_ios_simulator ;;
  xcframeworks) make_xcframeworks ;;
  all-android) fetch; build_android arm64 arm64; build_android arm arm; build_android x86_64 x86_64 ;;
  libssl) fetch; libssl_all ;;
  libssl-linux) fetch; libssl_one linux-x86_64 linux-x86_64; libssl_one linux-arm64 linux-aarch64 ;;
  libssl-linux-x86_64) fetch; libssl_one linux-x86_64 linux-x86_64 ;;
  libssl-linux-arm64) fetch; libssl_one linux-arm64 linux-aarch64 ;;
  libssl-android) android_env; libssl_one android-arm64 android-arm64 -D__ANDROID_API__=24; libssl_one android-arm android-arm -D__ANDROID_API__=24; libssl_one android-x86_64 android-x86_64 -D__ANDROID_API__=24 ;;
  *) echo "usage: $0 <macos|ios-device|ios-simulator|android-arm64|android-arm|android-x86_64|linux-x86_64|linux-arm64|all-apple|all-android|all-linux|xcframeworks|libssl|libssl-linux|libssl-linux-x86_64|libssl-linux-arm64|libssl-android>" >&2; exit 2 ;;
esac
