# レビュー成果物: PR #2 cycle 2（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/2
- head SHA: 1131669
- packet_bytes: 34872
- 送信範囲: 3fc1733 からの増分の差分、前回の成果物、関連ファイル `gui/Sources/MacCleanerApp/Model.swift`、タスク記録、概要。メモリは除外
- 結果: should-fix 1 件（前回の指摘は解消を確認）

以下は Codex の出力（原文）。

## MacCleaner PR #2 再レビュー

サイクル 2/3 · head `11316698b2807ad96ae4b982ee36c4dc42b60321` · [PR #2](https://github.com/Zappa0420/MacCleaner/pull/2)

- **`should-fix` · `gui/Sources/MacCleanerCore/Tree.swift:266`**  
  `/Applications/Foo.app` を指す同名のシンボリックリンクを `~/Applications` に置くと、同じアプリが 2 候補として数えられ、アプリ名由来のログとバンドル ID 由来のキャッシュが別グループに分かれます。`found` に追加する前に `resolvingSymlinksInPath()` で実体パスに揃え、一意性を判定してください。同じ実体へのリンクは 1 件、別実体の同名アプリは複数件と判定するテストを追加してください。

前回の指摘のうち、直下から 1 階層下のアプリの検出と、別実体の同名アプリがある場合の割り当て回避は、差分と追加テストで確認しました。テストの再実行と GUI 操作の確認は未実施です。

提示されたパケットに、明白な認証情報や実際の LAN IP アドレスは見当たりませんでした。
