#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

APP="dist/折页.app"
DEST="/Applications/折页.app"
OLD_DEST="/Applications/TabExplorer.app"
test -d "$APP" || { echo "先跑 make app"; exit 1; }

pkill -x "TabExplorer" >/dev/null 2>&1 || true
sleep 0.4
rm -rf "$OLD_DEST" "$DEST"
ditto "$APP" "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
open "$DEST"
echo "installed: $DEST"
