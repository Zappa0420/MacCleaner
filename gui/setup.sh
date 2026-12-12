#!/bin/sh
# ビルドに必要なものがそろっているかを調べ、足りなければ入れ方を案内する。
# 使い方: sh gui/setup.sh   （問題がなければ、続けて sh gui/build-app.sh）
#
# 自動で行うのは、開発ツール（Command Line Tools）のインストール画面を開くことだけ。
# それ以外は何も変更しない。
set -u

ok=1
pass() { echo "OK   $1"; }
fail() { echo "不足 $1"; ok=0; }

# 1. macOS のバージョン（アプリは macOS 14 以上が対象）
if [ "$(uname -s)" != "Darwin" ]; then
    echo "このアプリは macOS 専用です。"
    exit 1
fi
os_version=$(sw_vers -productVersion)
os_major=${os_version%%.*}
if [ "$os_major" -ge 14 ]; then
    pass "macOS $os_version"
else
    fail "macOS $os_version（14 以上が必要です）"
fi

# 2. 開発ツール。Xcode か Command Line Tools のどちらかがあればよい
CLT_DIR=${MACCLEANER_CLT_DIR:-/Library/Developer/CommandLineTools}  # 環境変数は分岐の動作確認用。存在の確認にだけ使う
if developer_dir=$(xcode-select -p 2>/dev/null) && [ -d "$developer_dir" ]; then
    pass "開発ツール: $developer_dir"
elif [ -x "$CLT_DIR/usr/bin/swift" ]; then
    # 開発ツール自体は入っているが、選択先が無効（Xcode を移動・削除した後など）。
    # 選択先の変更は管理者権限が要るので、自動では行わず案内だけする
    fail "開発ツールの選択先が無効です（Command Line Tools は入っています）"
    echo "     次のコマンドで選択先を切り替えてから、もう一度このスクリプトを実行してください:"
    # 案内するコマンドは標準の場所に固定する（環境変数の値を貼り付け用のコマンドに混ぜない）
    echo "       sudo xcode-select --switch /Library/Developer/CommandLineTools"
    exit 1
else
    fail "開発ツール（Command Line Tools）が入っていません"
    echo "     インストール画面を開きます。終わったら、もう一度このスクリプトを実行してください。"
    xcode-select --install 2>/dev/null || echo "     開けませんでした。ターミナルで xcode-select --install を実行してください。"
    exit 1
fi

# 3. Swift（パッケージの指定は 5.9 以上）
if swift_path=$(xcrun --find swift 2>/dev/null); then
    swift_version=$("$swift_path" --version 2>/dev/null | sed -n 's/.*Swift version \([0-9]*\.[0-9]*\).*/\1/p' | head -1)
    swift_major=${swift_version%%.*}
    swift_minor=${swift_version#*.}
    if [ -n "$swift_version" ] && { [ "$swift_major" -gt 5 ] || { [ "$swift_major" -eq 5 ] && [ "$swift_minor" -ge 9 ]; }; }; then
        pass "Swift $swift_version"
    else
        fail "Swift ${swift_version:-（バージョン不明）}（5.9 以上が必要です。開発ツールを更新してください）"
    fi
else
    fail "swift が見つかりません（開発ツールを入れ直してください: xcode-select --install）"
fi

# 4. macOS の SDK
if sdk_path=$(xcrun --sdk macosx --show-sdk-path 2>/dev/null) && [ -d "$sdk_path" ]; then
    pass "SDK: $sdk_path"
else
    fail "macOS の SDK が見つかりません（開発ツールを入れ直してください: xcode-select --install）"
fi

# 5. Python 3.9 以上。アプリが実行時に探すのと同じ順で調べる
python_found=""
for candidate in /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
    if [ -x "$candidate" ] && "$candidate" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' 2>/dev/null; then
        python_found=$candidate
        break
    fi
done
if [ -n "$python_found" ]; then
    pass "Python: ${python_found}（$("$python_found" -c 'import platform; print(platform.python_version())')）"
else
    fail "Python 3.9 以上が見つかりません（開発ツールに含まれます。Homebrew なら brew install python）"
fi

echo
if [ "$ok" -eq 1 ]; then
    echo "準備ができています。次のコマンドでビルドできます:"
    echo "  sh gui/build-app.sh"
else
    echo "不足しているものがあります。上の案内に沿って入れてから、もう一度実行してください。"
    exit 1
fi
