# レビュー成果物: PR #9 cycle 0（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/9
- head SHA: 3edb702
- packet_bytes: 28822
- 送信範囲: PR の差分、関連ファイル `maccleaner/scanners.py`、タスク記録。「Project overview」の本文とメモリは除外
- 結果: should-fix 2 件

以下は Codex の出力（原文）。

## レビューサイクル 0

head SHA `3edb7027564340614be1990e596ddf99342dbb1e` · [MacCleaner PR #9](https://github.com/Zappa0420/MacCleaner/pull/9)

- **should-fix** `tests/test_maccleaner.py:119–120`  
  Linux では `os.chflags` が提供されないため、追加した 2 件のテストが `AttributeError` で失敗します。対象パスの `os.lstat()` の戻り値に `st_flags` を持たせるテストにすれば、Linux と macOS の両方で除外ロジックを検証できます。実際の `chflags` を使うテストも残す場合は、対応環境に限定してください。

- **should-fix** `maccleaner/scanners.py:326`  
  `~/Library/Logs` 配下で `UF_IMMUTABLE` が付いたディレクトリの直下に古いログがあると、最後の検査はログ自身のフラグしか見ないため、親ディレクトリから移動できないログが削除候補に残ります。`scan_logs()` で探索ルートと各サブディレクトリの immutable フラグを確認し、該当するディレクトリへの探索を打ち切ってください。
