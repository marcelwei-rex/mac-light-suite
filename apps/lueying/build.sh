#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_DISPLAY_NAME="掠影"
EXEC_NAME="KuaiTu"
APP="dist/${APP_DISPLAY_NAME}.app"
SWIFTC="${SWIFTC:-/Library/Developer/CommandLineTools/usr/bin/swiftc}"
[ -x "$SWIFTC" ] || SWIFTC="swiftc"

if [ -z "${SDKROOT:-}" ]; then
  if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk" ]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"
  else
    export SDKROOT="$(xcrun --show-sdk-path)"
  fi
fi

INSTALL_MODE="${1:-install}"

echo "==> 编译 ${APP_DISPLAY_NAME}"
mkdir -p build dist
"$SWIFTC" -swift-version 5 -O -sdk "$SDKROOT" src/main.swift -o "build/${EXEC_NAME}"

echo "==> 组装 .app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "build/${EXEC_NAME}" "$APP/Contents/MacOS/${EXEC_NAME}"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Contents/Info.plist" >/dev/null

echo "==> 签名"
SIGN_ID="${CODESIGN_IDENTITY:-${KUAITU_SIGN_ID:-}}"
if [ -z "$SIGN_ID" ] && security find-identity -v -p codesigning 2>/dev/null | grep -q "FindFast Local Signing"; then
  SIGN_ID="FindFast Local Signing"
fi
if [ -n "$SIGN_ID" ]; then
  codesign --force --options runtime --sign "$SIGN_ID" "$APP" 2>&1 | sed 's/^/    /'
else
  codesign --force --sign - --timestamp=none "$APP" 2>&1 | sed 's/^/    /'
fi
codesign --verify --deep --strict "$APP" 2>&1 | sed 's/^/    /'
echo "built: $APP"

if [ "$INSTALL_MODE" = "--no-install" ]; then
  exit 0
fi

echo "==> 安装到 /Applications/${APP_DISPLAY_NAME}.app"
pkill -x "$EXEC_NAME" >/dev/null 2>&1 || true
sleep 0.3
rm -rf "/Applications/KuaiTu.app" "/Applications/${APP_DISPLAY_NAME}.app"
ditto "$APP" "/Applications/${APP_DISPLAY_NAME}.app"

echo "==> 注册到 LaunchServices"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/${APP_DISPLAY_NAME}.app"

echo "完成: /Applications/${APP_DISPLAY_NAME}.app"
