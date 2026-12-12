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
ARCH=$(lipo -archs "$APP/Contents/MacOS/MacCleaner" | tr ' ' '-')
DMG="$GUI_DIR/build/MacCleaner-$VERSION-$ARCH.dmg"

# イメージに入れる内容を一時フォルダに並べる（終了時に一時フォルダごと消す）
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

# 以前の成果物を消すのは build/ 配下の決まった名前だけ
rm -f "$DMG"
hdiutil create -quiet -volname "MacCleaner $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
hdiutil verify -quiet "$DMG"

echo "作成しました: $DMG"
echo "SHA-256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
