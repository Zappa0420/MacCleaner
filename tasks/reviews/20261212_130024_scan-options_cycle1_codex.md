# レビュー成果物: PR #11 cycle 1（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/11
- head SHA: 25bc628（ce54166 からの増分）
- packet_bytes: 61279
- 送信範囲: 増分の差分、前回の指摘、関連ファイル `maccleaner/trash.py`・`maccleaner/config.py`、タスク記録。「Project overview」の本文とメモリは除外
- 結果: blocker 1 件、should-fix 1 件（前回の残り 3 件は解消）

以下は Codex の出力（原文）。

## MacCleaner レビュー cycle 1

Head SHA `25bc628` · blocker 1 件、should-fix 1 件。[PR #11](https://github.com/Zappa0420/MacCleaner/pull/11)

1. **`blocker` — `maccleaner/config.py:147`、`maccleaner/trash.py:121`**  
   大文字小文字を区別しない APFS で `~/Library/Caches/App/keep` を `~/Library/Caches/app/keep` として除外すると、`realpath` 後も綴りの違いが残るため、親の `App` が一覧と削除時の検査を通り、`keep` ごと消去され得ます。前回の除外に関する blocker はこの条件で残っています。既存のパスは祖先も含めてデバイス番号と inode で照合し、大小文字の違うパスで除外しても、親が一覧に出ず、ゴミ箱への移動と完全消去の両方で拒否されることを確認してください。

2. **`should-fix` — `maccleaner/trash.py:262`**  
   自分が所有する `.DS_Store` に読み取り権限がなく、親ディレクトリには書き込みと検索の権限がある場合、スキャンには表示されますが、完全消去は `O_RDONLY` で開く段階で失敗します。`.DS_Store` は名前と通常ファイルであることを確認し、先頭バイトを読む処理は `._` ファイルに限定してください。

前回の残り3件は、AppleDouble の内容確認、保護対象の祖先確認、取り外し済みの探索先の除去が差分に入っていることを確認しました。提示パケットの静的レビューで、テストは再実行していません。パケットの目視では明らかな認証情報や秘密鍵は見当たりませんでした。
