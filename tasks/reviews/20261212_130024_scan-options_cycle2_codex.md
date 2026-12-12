# レビュー成果物: PR #11 cycle 2（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/11
- head SHA: 9c94f10（2459cc4 からの増分）
- packet_bytes: 36840
- 送信範囲: 増分の差分、前回の指摘、関連ファイル `maccleaner/config.py`、タスク記録。「Project overview」の本文とメモリは除外
- 結果: should-fix 1 件（前回の 2 件は解消）

以下は Codex の出力（原文）。

## MacCleaner レビュー cycle 2

Head SHA `9c94f10` · `should-fix` 1 件。[PR #11](https://github.com/Zappa0420/MacCleaner/pull/11)

**`should-fix` — `maccleaner/scanners.py:373`、`maccleaner/config.py:102`**

大文字小文字を区別しない APFS で、探索先の `Photos/Albums/Keep` を `Photos/albums/KEEP` として除外すると、今回の inode 照合は祖先の `Albums` にも一致します。`scan_macfiles` はその時点で `Albums` 全体を探索から外すため、除外範囲外の `Photos/Albums/Other/.DS_Store` も一覧に出ず、選択して削除できません。

探索時の枝刈りには、除外先そのものと配下に一致する判定を使ってください。候補の絞り込みと削除時の検査では、除外先を含む祖先も保護する現在の判定が必要です。別の綴りで `Keep` を除外した場合に、`Keep` 配下のファイルが一覧から外れ、`Other/.DS_Store` が一覧に残ることをテストで確認してください。

前回の 2 件は提示差分で解消を確認しました。除外先を含む親フォルダは inode 照合で保護され、読み取り権限のない `.DS_Store` は削除時の内容読み取りを省きます。提示パケットの静的レビューで、テストは再実行していません。目視では明らかな認証情報や秘密鍵は見当たりませんでした。
