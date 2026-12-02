#!/bin/bash
# 用法: bash scripts/icon-from-png.sh <输入 PNG> [--no-mask]
set -euo pipefail
IN="${1:?usage: icon-from-png.sh <png> [--no-mask]}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
swift "$ROOT/scripts/icon-from-png.swift" "$IN" "$TMP/icon_512x512@2x.png" ${2:-} >/dev/null
SET="$TMP/AppIcon.iconset"
mkdir -p "$SET"
cp "$TMP/icon_512x512@2x.png" "$SET/icon_512x512@2x.png"
for spec in "16 icon_16x16" "32 icon_16x16@2x" "32 icon_32x32" "64 icon_32x32@2x" "128 icon_128x128" "256 icon_128x128@2x" "256 icon_256x256" "512 icon_256x256@2x" "512 icon_512x512"; do
  size=${spec%% *}; name=${spec##* }
  sips -z "$size" "$size" "$TMP/icon_512x512@2x.png" --out "$SET/$name.png" >/dev/null
done
iconutil -c icns "$SET" -o "$ROOT/Resources/AppIcon.icns"
echo "wrote Resources/AppIcon.icns ($(du -h "$ROOT/Resources/AppIcon.icns" | cut -f1))"
