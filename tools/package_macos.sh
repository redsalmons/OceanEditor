#!/usr/bin/env bash
# Packages the macOS app as a universal (arm64 + x86_64) DMG installer.
# Usage: tools/package_macos.sh [--skip-build]
#   --skip-build   reuse the existing build/macos Release product instead of rebuilding
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/app"
BUILT_APP="$APP_DIR/build/macos/Build/Products/Release/Adamant.app"
APP_NAME="Adamant"
VOLUME_NAME="Adamant"

VERSION="$(grep -m1 '^version:' "$APP_DIR/pubspec.yaml" | awk '{print $2}' | cut -d+ -f1)"
DMG="$ROOT/dist/Adamant-$VERSION-macos-universal.dmg"

if [ "${1:-}" != "--skip-build" ]; then
  (cd "$APP_DIR" && flutter build macos --release)
fi
[ -d "$BUILT_APP" ] || { echo "missing $BUILT_APP" >&2; exit 1; }

echo "== checking universal binaries"
fail=0
while IFS= read -r -d '' f; do
  info="$(lipo -info "$f" 2>/dev/null || true)"
  case "$info" in
    *arm64*x86_64*|*x86_64*arm64*) ;;
    *arm64*|*x86_64*) echo "  single-arch: $info"; fail=1 ;;
  esac
done < <(find "$BUILT_APP" -type f -perm +111 -print0)
[ "$fail" = 0 ] || { echo "not all binaries are universal" >&2; exit 1; }

echo "== staging DMG contents"
STAGE="$(mktemp -d /tmp/adamant-dmg.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$BUILT_APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

echo "== creating $DMG"
mkdir -p "$ROOT/dist"
hdiutil create -volname "$VOLUME_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG"

echo "== verifying DMG"
MOUNT="$(hdiutil attach -nobrowse -readonly "$DMG" | awk '/\/Volumes\//{print $NF; exit}')"
trap 'rm -rf "$STAGE"; hdiutil detach "$MOUNT" -quiet 2>/dev/null || true' EXIT
[ -d "$MOUNT/$APP_NAME.app" ] || { echo "app missing inside DMG" >&2; exit 1; }
[ -L "$MOUNT/Applications" ] || { echo "Applications link missing inside DMG" >&2; exit 1; }
lipo -info "$MOUNT/$APP_NAME.app/Contents/MacOS/Adamant" | grep -q 'x86_64 arm64' \
  || { echo "installed binary is not universal" >&2; exit 1; }
hdiutil detach "$MOUNT" -quiet

echo "done: $DMG"
