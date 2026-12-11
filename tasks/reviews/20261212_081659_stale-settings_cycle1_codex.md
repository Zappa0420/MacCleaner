# レビュー成果物: PR #3 cycle 1（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/3
- head SHA: 2abb8c2
- packet_bytes: 57665
- 送信範囲: d500218 からの増分の差分、前回の成果物、関連ファイル `maccleaner/refs.py`、タスク記録、概要。メモリは除外
- 結果: should-fix 1 件、nit 1 件（前回の 3 件は解消を確認）

以下は Codex の出力（原文）。

## MacCleaner PR #3 レビューサイクル 1

Head SHA `2abb8c286f6d58bfb435882c3c0c8b451c264c91` · [PR #3](https://github.com/Zappa0420/MacCleaner/pull/3)

前回の3件は差分上で解消を確認しました。起動先の権限エラーでは設定を保持し、参照元からの除外はユーザーの `LaunchAgents` に限定されています。ByHost のテストは、ホスト識別子を除いたバンドル ID が Spotlight に渡ることを検証しています。

1. **`should-fix` · `tests/test_maccleaner.py:192`**  
   root 権限でテストを実行する Linux CI では、`chmod(0)` 後もディレクトリを検索できるため、`com.locked.missing` が正しく検出され、`[]` を期待するテストが失敗します。対象の起動先に対する `os.stat()` だけが `PermissionError` を返すようにモックし、実行ユーザーの権限に依存せず保持処理を検証してください。

2. **`nit` · `maccleaner/refs.py:80`**  
   `Program` に NUL を含む絶対パスが入った plist では、`os.stat()` の `ValueError` が伝播してスキャンが中断します。従来の `os.path.exists()` はこの入力を内部で処理していました。NUL を含む起動先は判定不能として保持してください。

共有前の目視確認では、明白な認証情報や実際の LAN アドレスは見当たりませんでした。パケットには PR URL、コミット SHA、端末構成、ローカルのボリューム名とパスが含まれています。提示パケットの静的レビューのみ実施し、テストの再実行、GUI の目視確認、外部への転送は未実施です。
