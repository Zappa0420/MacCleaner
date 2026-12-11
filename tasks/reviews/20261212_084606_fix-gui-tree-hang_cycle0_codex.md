# レビュー成果物: PR #4 cycle 0（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/4
- head SHA: f75c8d1（資料の差分。1412942 との違いはタスク記録のみ）
- packet_bytes: 58694
- 送信範囲: PR の差分、関連ファイル `gui/Sources/MacCleanerApp/Model.swift`・`gui/Sources/MacCleanerApp/ContentView.swift`、タスク記録、概要。メモリは除外
- 結果: should-fix 2 件

以下は Codex の出力（原文）。

[PR #4](https://github.com/Zappa0420/MacCleaner/pull/4)

- **should-fix** `gui/Sources/MacCleanerApp/OutlineTable.swift` 298行付近（`makeMenu()`）  
  パスを持たない「分類なし」などのグループだけを右クリックすると、「Finder で表示」が有効に見えますが、押しても何も起きません。新しいメニューは項目の有効性を対象パスに応じて判定しておらず、従来は `.disabled(paths.isEmpty)` で無効にしていました。メニューの検証時に対象パスの有無を判定し、パスがなければ項目を無効にしてください。
- **should-fix** `gui/Sources/MacCleanerApp/OutlineTable.swift` 340行付近（`NameCell`）  
  VoiceOver で一覧のチェックボックスに移動すると、空タイトルでアクセシビリティラベルも設定されていないため、チェック対象の名前を読み上げから特定できません。セルを設定するたびに、行名と操作を含むアクセシビリティラベルをボタンに設定し、フォルダの混在状態も読み上げで確認してください。

大規模階層の展開時間と既存テストの成功はパケットの報告に基づきます。従来機能の GUI 操作は未確認です。パケットの目視確認では、認証情報や実際の LAN アドレスは見当たりませんでした。
