#!/bin/sh
# 配布用のディスクイメージ（DMG）を作る。出力先: gui/build/MacCleaner-<バージョン>-<CPU の種類>.dmg
# 使い方: sh gui/build-dmg.sh
#
# 中身は MacCleaner.app と、ドラッグして入れるための「アプリケーション」フォルダへのリンク。
# アプリの署名は簡易署名（開発元の証明なし）なので、ほかの Mac では初回の起動時に
# 「開発元を確認できない」という警告が出る。README の「配布」を参照。
set -eu

GUI_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_DIR=$(dirname "$GUI_DIR")
APP="$GUI_DIR/build/MacCleaner.app"
VERSION=$(sed -n 's/^__version__ = "\(.*\)"$/\1/p' "$REPO_DIR/maccleaner/__init__.py")

sh "$GUI_DIR/build-app.sh"

# 実行ファイルが対応する CPU の種類（arm64 など）をファイル名に入れる
# （lipo の失敗で止まるよう、取得と整形を分ける）
ARCHS=$(lipo -archs "$APP/Contents/MacOS/MacCleaner")
ARCH=$(printf '%s' "$ARCHS" | tr ' ' '-')
if [ -z "$ARCH" ]; then
    echo "実行ファイルの CPU の種類を調べられませんでした。" >&2
    exit 1
fi
DMG="$GUI_DIR/build/MacCleaner-$VERSION-$ARCH.dmg"

# イメージに入れる内容を一時フォルダに並べる（終了時に一時フォルダごと消す）。
# 新しい DMG も、まず出力先と同じ場所の作業用フォルダに作る
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
WORK=$(mktemp -d "$GUI_DIR/build/dmg-work.XXXXXX")
trap 'rm -rf "$STAGE" "$WORK"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

# 作成と検証が済んでから、以前の DMG を置き換える（途中で失敗しても以前のものは残る）
NEW="$WORK/$(basename "$DMG")"
hdiutil create -quiet -volname "MacCleaner $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$NEW"
hdiutil verify -quiet "$NEW"
mv -f "$NEW" "$DMG"

echo "作成しました: $DMG"
echo "SHA-256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
