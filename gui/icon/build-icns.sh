#!/bin/sh
# アイコンを描き直して gui/icon/AppIcon.icns を作り直す。
# 図案（make-icon.swift）を変えたときだけ実行する。アプリのビルドでは、できあがった AppIcon.icns を使う。
set -eu

ICON_DIR=$(cd "$(dirname "$0")" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

swift "$ICON_DIR/make-icon.swift" "$WORK/icon-1024.png"

# iconutil が求める名前と大きさ（各サイズの等倍と 2 倍）
SET="$WORK/AppIcon.iconset"
mkdir "$SET"
for size in 16 32 128 256 512; do
    double=$((size * 2))
    sips -z "$size" "$size" "$WORK/icon-1024.png" --out "$SET/icon_${size}x${size}.png" >/dev/null
    sips -z "$double" "$double" "$WORK/icon-1024.png" --out "$SET/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$SET" -o "$ICON_DIR/AppIcon.icns"
echo "作成しました: $ICON_DIR/AppIcon.icns"
