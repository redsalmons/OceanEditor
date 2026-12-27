#!/usr/bin/env bash
# Merges two thin single-arch macOS .app bundles into one universal .app.
# Flutter has no --universal flag for macOS, so the per-arch CI artifacts are lipo-merged here.
# Usage: tools/macos_universal.sh <arm64.app> <x86_64.app> <out.app>
set -euo pipefail

ARM="$1"; X64="$2"; OUT="$3"
[ -d "$ARM" ] && [ -d "$X64" ] || { echo "usage: $0 <arm64.app> <x86_64.app> <out.app>" >&2; exit 2; }

rm -rf "$OUT"
ditto "$ARM" "$OUT"

# Every Mach-O in the x86_64 bundle gets a universal twin built from the arm64 counterpart.
merged=0; skipped=0
while IFS= read -r f; do
  rel="${f#./}"
  lipo -info "$f" >/dev/null 2>&1 || continue
  arm="$ARM/$rel"
  if [ ! -f "$arm" ] || ! lipo -info "$arm" >/dev/null 2>&1; then
    echo "WARN: no arm64 counterpart for $rel" >&2
    skipped=$((skipped + 1))
    continue
  fi
  lipo -create "$arm" "$f" -output "$OUT/$rel"
  merged=$((merged + 1))
done < <(cd "$X64" && find . -type f)

echo "lipo-merged $merged binaries ($skipped skipped)"

# Mach-O files present only in the arm64 bundle would stay arm64-only; surface them.
while IFS= read -r f; do
  rel="${f#./}"
  lipo -info "$f" >/dev/null 2>&1 || continue
  [ -f "$X64/$rel" ] || echo "WARN: arm64-only Mach-O $rel" >&2
done < <(cd "$ARM" && find . -type f)

# Merging invalidates the signature; re-sign ad-hoc so the app still launches locally.
codesign --force --deep --sign - "$OUT" 2>/dev/null || echo "WARN: ad-hoc codesign failed" >&2
