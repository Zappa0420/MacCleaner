# レビュー成果物: PR #11 cycle 0（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/11
- head SHA: 3d67b2d
- packet_bytes: 94646
- 送信範囲: PR の差分、関連ファイル `maccleaner/trash.py`・`maccleaner/scanners.py`、タスク記録。「Project overview」の本文とメモリは除外
- 結果: blocker 1 件、should-fix 3 件

以下は Codex の出力（原文）。

MacCleaner レビュー cycle 0 / [PR #11](https://github.com/Zappa0420/MacCleaner/pull/11)  
Head SHA `3d67b2d755e2c5d1df4c5f5d245d0b47fdda5da2`

1. **`blocker` — `maccleaner/scanners.py:433`**  
   `is_excluded(item.path, settings)` は候補自身とその上位だけを比較するため、`~/Library/Caches/App/keep` を除外しても、十分に古い `~/Library/Caches/App` が削除候補に残り、削除すると `keep` も失われます。除外場所を内包するディレクトリ候補も一覧から外し、削除直前にも同じ境界を確認してください。キャッシュ内のサブフォルダを除外し、親が候補に出ず、削除されないことを回帰テストに加えてください。

2. **`should-fix` — `maccleaner/trash.py:44`、`maccleaner/trash.py:96`**  
   追加した削除許可は名前と通常ファイルかどうかだけで判定するため、指定フォルダ内の一般テキストファイル `._notes` を `move_many` や `delete_many` に渡すと削除できます。検出時の AppleDouble 判定を削除側でも共有し、完全消去では開いた親ディレクトリを基準に対象を再検査してください。

3. **`should-fix` — `maccleaner/scanners.py:364`**  
   スキップ判定が子ディレクトリにしか適用されないため、`.git` や `.Trashes`、`.app` を直接指定した場合や、その配下を開始地点にした場合は、保護対象内のファイルが削除候補になります。探索を始める前に、指定パスとその実体パスの祖先にも同じ判定を適用してください。

4. **`should-fix` — `gui/Sources/MacCleanerApp/Model.swift:263`、`maccleaner/cli.py:82`**  
   外付けディスクを含めてスキャンした後にそのディスクを取り外すと、内蔵ディスク上の項目だけを選んでも、保存済みの探索先が `clean` に渡されて処理全体が中断します。削除時に見つからない探索先を再確認し、その場所の選択項目は処理できない旨を表示したうえで、利用可能な場所の選択項目は処理してください。

パケットの目視では、明らかな認証情報や秘密鍵は見当たりませんでした。レビューは提示されたパケットに基づく静的確認です。外部への送信やテストの再実行は行っていません。
