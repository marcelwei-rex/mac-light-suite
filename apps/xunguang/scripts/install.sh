#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="寻光"
DIST="dist/${APP_NAME}.app"

if [ ! -d "$DIST" ]; then
  bash scripts/build-app.sh
fi

pkill -TERM -x "findfast" >/dev/null 2>&1 || true
sleep 0.6
rm -rf "/Applications/${APP_NAME}.app"
ditto "$DIST" "/Applications/${APP_NAME}.app"

# CLI：软链到 PATH（指向 .app 包内副本，清理仓库不会断链）
mkdir -p "$HOME/.local/bin"
ln -sf "/Applications/${APP_NAME}.app/Contents/MacOS/findfast" "$HOME/.local/bin/findfast" 2>/dev/null || true
if [ -x "/Applications/${APP_NAME}.app/Contents/MacOS/ff" ]; then
  ln -sf "/Applications/${APP_NAME}.app/Contents/MacOS/ff" "$HOME/.local/bin/ff"
elif [ -x ".build/release/ff" ]; then
  ln -sf "$PWD/.build/release/ff" "$HOME/.local/bin/ff"
fi

open "/Applications/${APP_NAME}.app"
echo "installed: /Applications/${APP_NAME}.app"
