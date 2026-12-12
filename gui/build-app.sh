#!/bin/sh
# MacCleaner.app を組み立てる。出力先: gui/build/MacCleaner.app
# 検出本体の Python パッケージ（maccleaner）をアプリ内の Resources/python に同梱する。
set -eu

GUI_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_DIR=$(dirname "$GUI_DIR")
APP="$GUI_DIR/build/MacCleaner.app"
VERSION=$(sed -n 's/^__version__ = "\(.*\)"$/\1/p' "$REPO_DIR/maccleaner/__init__.py")

swift build -c release --package-path "$GUI_DIR"
BIN=$(swift build -c release --package-path "$GUI_DIR" --show-bin-path)/MacCleanerApp

# 以前の成果物を消すのは build/ 配下の決まった場所だけ
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/python/maccleaner"
cp "$BIN" "$APP/Contents/MacOS/MacCleaner"
cp "$REPO_DIR"/maccleaner/*.py "$APP/Contents/Resources/python/maccleaner/"
# アイコン（図案を変えたときは gui/icon/build-icns.sh で作り直す）
cp "$GUI_DIR/icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>MacCleaner</string>
    <key>CFBundleDisplayName</key><string>MacCleaner</string>
    <key>CFBundleIdentifier</key><string>local.maccleaner.app</string>
    <key>CFBundleExecutable</key><string>MacCleaner</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>CFBundleDevelopmentRegion</key><string>ja</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSDesktopFolderUsageDescription</key><string>指定された場所から Mac 特有のファイルを探すために使います。</string>
    <key>NSDocumentsFolderUsageDescription</key><string>指定された場所から Mac 特有のファイルを探すために使います。</string>
    <key>NSDownloadsFolderUsageDescription</key><string>指定された場所から Mac 特有のファイルを探すために使います。</string>
    <key>NSRemovableVolumesUsageDescription</key><string>指定されたディスクから Mac 特有のファイルを探すために使います。</string>
    <key>NSNetworkVolumesUsageDescription</key><string>指定されたディスクから Mac 特有のファイルを探すために使います。</string>
</dict>
</plist>
EOF

# 配布用の署名ではなく、この Mac で起動するための簡易署名
codesign --force --sign - "$APP" >/dev/null
echo "作成しました: $APP"
