#!/usr/bin/env bash
# Builds static zlib (libz.a) for OceanDiary Linux targets. Linux links everything statically except
# libc/dbus/glib, so the core and libcurl take zlib from third_party instead of the system shared lib.
# Usage: tools/build_zlib.sh <linux-x86_64|linux-arm64|all-linux>
set -euo pipefail

ZLIB_VERSION="${ZLIB_VERSION:-1.3.1}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_ROOT="$ROOT/packages/oceandiary_core/third_party/zlib"
CACHE="$ROOT/tools/.cache"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || nproc)"
TARBALL="zlib-$ZLIB_VERSION.tar.gz"
URL="https://github.com/madler/zlib/releases/download/v$ZLIB_VERSION/$TARBALL"

fetch() {
  mkdir -p "$CACHE"
  if [ ! -f "$CACHE/$TARBALL" ]; then
    # The GitHub release asset is the same tarball as zlib.net's; fall back to the source archive.
    curl -fsSL "$URL" -o "$CACHE/$TARBALL" \
      || curl -fsSL "https://github.com/madler/zlib/archive/refs/tags/v$ZLIB_VERSION.tar.gz" -o "$CACHE/$TARBALL"
  fi
  [ -f "$CACHE/$TARBALL" ] || { echo "could not download zlib $ZLIB_VERSION" >&2; exit 1; }
}

# build_one <name>: native build on a matching-arch Linux runner.
build_one() {
  local name="$1"
  local out="$OUT_ROOT/$name" src="$CACHE/build-zlib-$name/zlib-$ZLIB_VERSION"
  if [ -f "$out/lib/libz.a" ]; then echo "[skip] $name"; return; fi
  echo "[build] $name"
  rm -rf "$CACHE/build-zlib-$name"; mkdir -p "$CACHE/build-zlib-$name"
  tar -xzf "$CACHE/$TARBALL" -C "$CACHE/build-zlib-$name"
  # --static builds only the static library; install layout matches the openssl/curl third_party dirs.
  (cd "$src" && ./configure --static --prefix="$out" >/dev/null && make -j"$JOBS" install >/dev/null)
  rm -rf "$CACHE/build-zlib-$name"
  rm -rf "$out/share" "$out/lib/pkgconfig" "$out/lib/cmake"
}

case "${1:-}" in
  linux-x86_64) fetch; build_one linux-x86_64 ;;
  linux-arm64) fetch; build_one linux-arm64 ;;
  all-linux) fetch; build_one linux-x86_64; build_one linux-arm64 ;;
  *) echo "usage: $0 <linux-x86_64|linux-arm64|all-linux>" >&2; exit 2 ;;
esac
