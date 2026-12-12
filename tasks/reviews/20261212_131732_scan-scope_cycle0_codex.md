# レビュー成果物: PR #12 cycle 0（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/12
- head SHA: 1b6901f
- packet_bytes: 65330
- 送信範囲: PR の差分、関連ファイル `gui/Sources/MacCleanerApp/Model.swift`、タスク記録。「Project overview」の本文とメモリは除外
- 結果: should-fix 3 件

以下は Codex の出力（原文）。

## レビューサイクル 0

[PR #12](https://github.com/Zappa0420/MacCleaner/pull/12) · head `1b6901f1d021821f60c09a0742be0def875827e0`

1. **should-fix** `gui/Sources/MacCleanerApp/ContentView.swift:126`  
   一覧上部の「再スキャン」は `model.scan()` を直接呼びます。利用者が選択画面で外付け・ネットワークの場所を追加して閉じたあと、このボタンを押すと、選択画面で確認する機会を挟まずにその場所のスキャンが始まります。ツールバーと同じ `model.openSettings()` を呼び、手動の再スキャンも選択画面から開始してください。

2. **should-fix** `gui/Sources/MacCleanerApp/Model.swift` の `removeChecked` 末尾  
   削除後の `scan()` は現在の `options` を読みます。ログだけをスキャンしたあと、選択画面でログを外してネットワークの場所を追加し、表示中のログを削除すると、自動再スキャンは直前のログの選択に戻らず、新しく追加したネットワークの場所を走査します。自動再スキャンには一覧を生成したときの選択を明示的に渡し、その選択で対象の存在確認をやり直してください。

3. **should-fix** `gui/Sources/MacCleanerApp/Model.swift:149`、`checkedOffDiskCount`  
   削除確認は前回の `usedOptions` を使う一方、ディスク種別は現在の登録場所で作り直した `volumeKinds` から読みます。外付けディスク内のサブフォルダをスキャンしたあと、その登録を外して既存の結果を削除しようとすると、サブフォルダの種別が辞書から消え、`.builtIn` にフォールバックするため、削除確認に件数も注意も表示されません。削除確認では前回のスキャン対象について種別を取得し、判定できない場合は警告を表示してください。
