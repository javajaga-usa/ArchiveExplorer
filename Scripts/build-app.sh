#!/bin/bash
# Builds ArchiveExplorer.app into ./build using Swift Package Manager (Command Line Tools are enough).
# Usage:  Scripts/build-app.sh [--sign "Developer ID Application: Your Name (TEAMID)"]
#
# 7-Zip: the app bundles `7zz` at Contents/Helpers/7zz so encrypted 7z/RAR, AES zips,
# multi-part sets and .zst work on any Mac. The binary is taken from $SEVENZIP_BIN, else
# Homebrew (`brew install sevenzip`), else PATH. Without one the app still builds and
# falls back to a 7zz/unar installed on the Mac at run time.
set -euo pipefail
cd "$(dirname "$0")/.."

SIGN_ID="-"   # ad-hoc signature by default
if [[ "${1:-}" == "--sign" ]]; then SIGN_ID="$2"; fi

echo "▸ Building release binary…"
swift build -c release --product ArchiveExplorer 2>&1 | tail -n 3
BIN="$(swift build -c release --show-bin-path)/ArchiveExplorer"

APP="build/Archive Explorer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN" "$APP/Contents/MacOS/ArchiveExplorer"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" || true
fi

SEVENZIP="${SEVENZIP_BIN:-}"
for c in /opt/homebrew/bin/7zz /usr/local/bin/7zz "$(command -v 7zz || true)"; do
  [[ -z "$SEVENZIP" && -n "$c" && -x "$c" ]] && SEVENZIP="$c"
done
if [[ -n "$SEVENZIP" ]]; then
  REAL="$(python3 -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' "$SEVENZIP")"
  echo "▸ Bundling 7-Zip from $REAL"
  cp "$REAL" "$APP/Contents/Helpers/7zz"
  chmod 755 "$APP/Contents/Helpers/7zz"
  cp Resources/7-Zip-License.txt "$APP/Contents/Resources/7-Zip-License.txt"
else
  echo "⚠︎ No 7zz found (brew install sevenzip). Building without bundled 7-Zip."
  rmdir "$APP/Contents/Helpers"
fi

echo "▸ Signing ($SIGN_ID)…"
xattr -cr "$APP"   # strip Finder/quarantine metadata that breaks strict signature checks
if [[ -f "$APP/Contents/Helpers/7zz" ]]; then
  # Nested code is signed first, with the same identity and hardened runtime.
  codesign --force --options runtime --sign "$SIGN_ID" "$APP/Contents/Helpers/7zz"
fi
codesign --force --options runtime \
  --entitlements Resources/ArchiveExplorer.entitlements \
  --sign "$SIGN_ID" "$APP"
codesign --verify --deep --strict "$APP" && echo "▸ Signature verified"

echo "✓ Built: $APP"
echo "  Run:  open \"$APP\""
