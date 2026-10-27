#!/bin/bash
# Builds ArchiveExplorer.app into ./build using Swift Package Manager.
# Usage:  Scripts/build-app.sh [--sign "Developer ID Application: Your Name (TEAMID)"]
set -euo pipefail
cd "$(dirname "$0")/.."

SIGN_ID="-"   # ad-hoc signature by default
if [[ "${1:-}" == "--sign" ]]; then SIGN_ID="$2"; fi

echo "▸ Building release binary…"
swift build -c release 2>&1 | tail -n 3
BIN="$(swift build -c release --show-bin-path)/ArchiveExplorer"

APP="build/Archive Explorer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ArchiveExplorer"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" || true
fi

echo "▸ Signing ($SIGN_ID)…"
xattr -cr "$APP"   # strip Finder/quarantine metadata that breaks strict signature checks
codesign --force --deep --options runtime \
  --entitlements Resources/ArchiveExplorer.entitlements \
  --sign "$SIGN_ID" "$APP"

echo "✓ Built: $APP"
echo "  Run:  open \"$APP\""
