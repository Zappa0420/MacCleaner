# レビュー成果物: PR #12 追加分（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/12
- head SHA: caccca8（1e6bb36 からの増分）
- packet_bytes: 34970
- 送信範囲: 増分の差分、前回の成果物、関連ファイル `gui/Sources/MacCleanerApp/ContentView.swift`、タスク記録。「Project overview」の本文とメモリは除外
- 結果: should-fix 3 件
- 注: 「指摘なし」の後に再開した追加分への 1 回目のレビュー。Codex の本文は、これを「cycle 2」と表記している

以下は Codex の出力（原文）。

レビュー cycle 2 · [PR #12](https://github.com/Zappa0420/MacCleaner/pull/12) · head `caccca8`

- **`should-fix` — `gui/Sources/MacCleanerApp/SettingsView.swift:88`**  
  実機で外付けディスク上の見本フォルダを選んだ際、同じ対象を CLI ではスキャンできた一方、GUI では処理が完了せず、選んだ場所の結果を確認できませんでした。追加した注意文は macOS の許可待ちを説明していますが、許可ダイアログが実際に出たかは未確認です。GUI から許可を求める場面を再現し、許可後に完了することと、拒否時に待機が解除されることを確認してください。許可待ち以外に原因があれば、スキャンの起動経路を修正してください。

- **`should-fix` — `gui/Sources/MacCleanerApp/ContentView.swift:105`、`:120`**  
  撮影用の起動中にスキャンを待っているビューを閉じると、`.task` のキャンセル後も `try?` が `Task.sleep` の例外を握りつぶすため、`model.busy` が解除されるまでループが待機なしで回り続けます。撮影前の待機でもキャンセルを無視するため、ビューを閉じた後に撮影と `exit(0)` が走り得ます。すべての待機でキャンセルを検知した時点で `runLaunchHook()` を終了してください。

- **`should-fix` — `gui/Sources/MacCleanerApp/ContentView.swift:122`、`gui/Sources/MacCleanerApp/Snapshot.swift:25`**  
  撮影先の親ディレクトリが存在しない場合や書き込み権限がない場合、PNG が一枚も生成されなくても `exit(0)` で終了するため、呼び出し元は撮影の失敗を検知できません。書き込みエラーを呼び出し元へ返し、撮影に失敗した場合は出力先と原因を標準エラーに出して非ゼロで終了してください。

前回のレビュー成果物（`df195b1`）には「指摘なし」とあり、今回のタスク記録にある未解決の `should-fix` 1 件の内容はパケットから特定できませんでした。レビューは提示された差分に基づき、実機での再現やファイルへの書き込みは行っていません。
