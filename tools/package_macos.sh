#!/usr/bin/env bash
# Packages the macOS app as a universal (arm64 + x86_64) DMG installer.
# Usage: tools/package_macos.sh [--skip-build]
#   --skip-build   reuse the existing build/macos Release product instead of rebuilding
# Optional env vars for Developer ID signing & notarization:
#   CODESIGN_IDENTITY  e.g. "Developer ID Application: Name (TEAMID)"
#   NOTARY_KEY         path to AuthKey_<KEYID>.p8
#   NOTARY_KEY_ID      App Store Connect API Key ID
#   NOTARY_ISSUER      App Store Connect Issuer UUID
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/app"
BUILT_APP="${BUILT_APP:-$APP_DIR/build/macos/Build/Products/Release/Adamant.app}"
ENTITLEMENTS="$APP_DIR/macos/Runner/Release.entitlements"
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

if [ -n "${CODESIGN_IDENTITY:-}" ]; then
  echo "== signing $APP_NAME.app with $CODESIGN_IDENTITY"
  sign() { codesign --force --options runtime --timestamp --sign "$CODESIGN_IDENTITY" "$@"; }
  find "$STAGE/$APP_NAME.app" -depth \( -name "*.dylib" -o -name "*.so" \) -print0 \
    | while IFS= read -r -d '' f; do sign "$f"; done
  find "$STAGE/$APP_NAME.app" -depth \( -name "*.bundle" -o -name "*.framework" -o -name "*.xpc" \) -print0 \
    | while IFS= read -r -d '' f; do sign "$f"; done
  sign --entitlements "$ENTITLEMENTS" "$STAGE/$APP_NAME.app"
  codesign --verify --deep --strict --verbose=2 "$STAGE/$APP_NAME.app"
fi

echo "== creating $DMG"
mkdir -p "$ROOT/dist"
hdiutil create -volname "$VOLUME_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG"

if [ -n "${CODESIGN_IDENTITY:-}" ]; then
  echo "== signing $DMG"
  codesign --force --timestamp --sign "$CODESIGN_IDENTITY" "$DMG"
  codesign --verify --strict --verbose=2 "$DMG"
fi

if [ -n "${CODESIGN_IDENTITY:-}" ] && [ -n "${NOTARY_KEY:-}" ] && [ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_ISSUER:-}" ]; then
  echo "== notarizing $DMG"
  xcrun notarytool submit "$DMG" \
    --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" --wait
  echo "== stapling $DMG"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl -a -t open --context context:primary-signature -v "$DMG"
fi

echo "== verifying DMG"
MOUNT="$(hdiutil attach -nobrowse -readonly "$DMG" | awk '/\/Volumes\//{print $NF; exit}')"
trap 'rm -rf "$STAGE"; hdiutil detach "$MOUNT" -quiet 2>/dev/null || true' EXIT
[ -d "$MOUNT/$APP_NAME.app" ] || { echo "app missing inside DMG" >&2; exit 1; }
[ -L "$MOUNT/Applications" ] || { echo "Applications link missing inside DMG" >&2; exit 1; }
lipo -info "$MOUNT/$APP_NAME.app/Contents/MacOS/Adamant" | grep -q 'x86_64 arm64' \
  || { echo "installed binary is not universal" >&2; exit 1; }
hdiutil detach "$MOUNT" -quiet

echo "done: $DMG"
