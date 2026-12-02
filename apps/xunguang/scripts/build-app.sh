#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="寻光"
BUILD_DIR=".build/release"
DIST="dist/${APP_NAME}.app"
SWIFT_BIN="${SWIFT:-/Library/Developer/CommandLineTools/usr/bin/swift}"
[ -x "$SWIFT_BIN" ] || SWIFT_BIN="swift"

if [ -z "${SDKROOT:-}" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk" ]; then
  export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"
fi
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modulecache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/modulecache"

"$SWIFT_BIN" build -c release --disable-sandbox

rm -rf "dist/${APP_NAME}.app"
mkdir -p "${DIST}/Contents/MacOS" "${DIST}/Contents/Resources"

cp "${BUILD_DIR}/findfast" "${DIST}/Contents/MacOS/findfast"
if [ -x "${BUILD_DIR}/ff" ]; then
  cp "${BUILD_DIR}/ff" "${DIST}/Contents/MacOS/ff"
fi
cp "Resources/Info.plist" "${DIST}/Contents/Info.plist"
printf 'APPL????' > "${DIST}/Contents/PkgInfo"

# 图标：有 iconset 就编译，没有就跳过（Dock 显示通用图标）
ICONSET="build/AppIcon.iconset"
if [ ! -f "Resources/AppIcon.icns" ]; then
  mkdir -p build "$ICONSET"
  "$SWIFT_BIN" scripts/make-icon.swift "build/icon_1024.png" >/dev/null
  for s in 16 32 64 128 256 512; do
    sips -z "$s" "$s" "build/icon_1024.png" --out "${ICONSET}/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z "$d" "$d" "build/icon_1024.png" --out "${ICONSET}/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "Resources/AppIcon.icns"
fi
cp "Resources/AppIcon.icns" "${DIST}/Contents/Resources/AppIcon.icns" 2>/dev/null || true

SIGN_ID="${CODESIGN_IDENTITY:-${FINDFAST_SIGN_ID:-}}"
if [ -z "$SIGN_ID" ] && security find-identity -v -p codesigning 2>/dev/null | grep -q "FindFast Local Signing"; then
  SIGN_ID="FindFast Local Signing"
fi
if [ -n "$SIGN_ID" ]; then
  # 稳定签名：TCC 授权在重新构建后仍然有效
  codesign --force --options runtime --sign "$SIGN_ID" "${DIST}"
else
  codesign --force --sign - --timestamp=none "${DIST}"
fi
codesign --verify --deep --strict "${DIST}"
echo "built: ${DIST}"
