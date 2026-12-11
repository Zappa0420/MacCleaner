# レビュー成果物: PR #3 cycle 0（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/3
- head SHA: d500218（資料の差分。b04589a との違いはタスク記録のみ）
- packet_bytes: 64680
- 送信範囲: PR の差分（基点 `feat-gui-folder-grouping`）、関連ファイル `maccleaner/scanners.py`・`maccleaner/refs.py`・`maccleaner/config.py`、タスク記録、概要。メモリは除外
- 結果: blocker 1 件、should-fix 2 件

以下は Codex の出力（原文）。

## MacCleaner PR #3 レビューサイクル 0

Head SHA `b04589a960a836d0be59904a46d2224932744567` · [PR #3](https://github.com/Zappa0420/MacCleaner/pull/3)

1. **blocker** `maccleaner/refs.py:78` (`is_broken_agent`)  
   `not os.path.exists(program)` は、親ディレクトリの検索権限がなく存在を確認できない場合にも `True` になります。権限が制限された場所に起動先があると、判定不能な LaunchAgent が「問題なし」として GUI で初期選択され、ゴミ箱への移動対象になります。`os.stat()` を使って `FileNotFoundError` と `NotADirectoryError` の場合だけ欠落と判定し、権限エラーなどの `OSError` では設定を残してください。

2. **should-fix** `maccleaner/refs.py:90` (`launchd_labels`)  
   参照元から壊れた設定を除外する処理が、`/Library/LaunchDaemons` と `/Library/LaunchAgents` にも適用されます。ユーザー権限では検索できないディレクトリにシステムデーモンの起動先があると、そのデーモンのラベルが参照元から外れ、従来は保護されていた設定が削除候補になります。壊れた設定の除外は `~/Library/LaunchAgents` に限定し、システム側のラベルは従来どおり収集してください。

3. **should-fix** `tests/test_maccleaner.py:195` (`test_byhost_preferences`)  
   インストール済みアプリの ByHost 設定は、ホスト識別子を除去しなくても既存の接頭辞判定で保護されます。そのため、識別子の除去が壊れていてもテストが通り、Spotlight でのみ見つかるアプリの設定を誤検出する回帰を見逃します。正規化済みのバンドル ID にだけ応答する Spotlight スタブを渡し、該当する設定が検出されないことを確認してください。

提示されたパケットを静的に確認しました。テストの再実行と外部への送信は行っていません。共有前の目視では認証情報らしき値は見当たりませんでした。パケットには PR URL、コミット SHA、端末構成、ローカルのボリューム名とパスが含まれています。
