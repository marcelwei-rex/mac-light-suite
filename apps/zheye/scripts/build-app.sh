#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

APP_DISPLAY_NAME="折页"
EXEC_NAME="TabExplorer"
BUILD_DIR="${TABEXPLORER_SCRATCH_DIR:-.build}/release"
DIST="${TABEXPLORER_DIST_DIR:-dist}/${APP_DISPLAY_NAME}.app"
SWIFT_BIN="${SWIFT:-/Library/Developer/CommandLineTools/usr/bin/swift}"
[ -x "$SWIFT_BIN" ] || SWIFT_BIN="swift"

if [ -z "${SDKROOT:-}" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk" ]; then
  export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"
fi
export CLANG_MODULE_CACHE_PATH="${TABEXPLORER_SCRATCH_DIR:-$PWD/.build}/modulecache"
export SWIFTPM_MODULECACHE_OVERRIDE="${TABEXPLORER_SCRATCH_DIR:-$PWD/.build}/modulecache"

SCRATCH_ARGS=()
if [ -n "${TABEXPLORER_SCRATCH_DIR:-}" ]; then
  SCRATCH_ARGS=(--scratch-path "$TABEXPLORER_SCRATCH_DIR")
fi

"$SWIFT_BIN" build -c release --disable-sandbox ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} --product "$EXEC_NAME"

rm -rf "$DIST"
mkdir -p "${DIST}/Contents/MacOS" "${DIST}/Contents/Resources"

BIN_PATH="${BUILD_DIR}/${EXEC_NAME}"
if [ ! -f "$BIN_PATH" ]; then
  BIN_PATH="${TABEXPLORER_SCRATCH_DIR:-.build}/arm64-apple-macosx/release/${EXEC_NAME}"
fi
cp "$BIN_PATH" "${DIST}/Contents/MacOS/${EXEC_NAME}"
cp "Resources/Info.plist" "${DIST}/Contents/Info.plist"

ICON_OUT="${TABEXPLORER_ICON_ICNS:-Resources/AppIcon.icns}"
if [ ! -f "$ICON_OUT" ]; then
  if [ -f "Resources/AppIcon_1024.png" ]; then
    python3 scripts/pack-icns.py "Resources/AppIcon_1024.png" "$ICON_OUT" >/dev/null
  else
    ICON_WORK="${TABEXPLORER_ICON_DIR:-build}"
    mkdir -p "$ICON_WORK" "$(dirname "$ICON_OUT")"
    "$SWIFT_BIN" scripts/make-icon.swift "${ICON_WORK}/icon_1024.png" "$ICON_OUT" >/dev/null
  fi
fi
cp "$ICON_OUT" "${DIST}/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "${DIST}/Contents/PkgInfo"

SIGN_ID="${CODESIGN_IDENTITY:-${TABEXPLORER_SIGN_ID:-}}"
if [ -z "$SIGN_ID" ] && security find-identity -v -p codesigning 2>/dev/null | grep -q "FindFast Local Signing"; then
  SIGN_ID="FindFast Local Signing"
fi
if [ -n "$SIGN_ID" ]; then
  codesign --force --options runtime --sign "$SIGN_ID" "$DIST"
else
  codesign --force --sign - "$DIST"
fi
codesign --verify --deep --strict "$DIST"
echo "built: ${DIST}"
