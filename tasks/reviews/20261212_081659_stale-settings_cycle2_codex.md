# レビュー成果物: PR #3 cycle 2（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/3
- head SHA: f78b110
- packet_bytes: 39305
- 送信範囲: 2abb8c2 からの増分の差分（PR #2 の修正の取り込みを含む）、前回の成果物、関連ファイル `maccleaner/refs.py`、タスク記録、概要。メモリは除外
- 結果: should-fix 1 件（前回の 2 件は解消を確認）。指摘は PR #2 から取り込んだコードに対するもので、PR #2 cycle 2 の指摘と同じ内容

以下は Codex の出力（原文）。

## MacCleaner PR #3 レビューサイクル 2

記録上の head SHA は `f78b1102780a24e01f6600265a9b7b24cf83211d` です。提示された working tree の差分を静的に確認しました。 [PR #3](https://github.com/Zappa0420/MacCleaner/pull/3)

前回の2件は解消しています。権限エラーのテストは対象パスの `os.stat()` だけを差し替え、差し替えを外すと同じ設定が検出されることも確認しています。NUL を含む起動先は `ValueError` を捕捉して保持し、バイナリ plist を使ったテストが追加されています。

- **`should-fix` · `gui/Sources/MacCleanerCore/Tree.swift:285`**  
  `/Applications/Foo.app` が `~/Applications/Foo.app` にもシンボリックリンクで置かれていると、`found.insert(app)` が同じアプリを別候補として数え、アプリ名で解決するログとバンドル ID で解決するキャッシュが別グループに分かれて一括選択できません。候補を `resolvingSymlinksInPath()` で正規化してから集合に入れ、一意性を判定してください。同じ実体へのリンクは1件、別の実体を持つ同名アプリは複数件になることをテストで確認できます。

共有前の確認では、明白な認証情報や実際の LAN IP アドレスは見当たりませんでした。パケットには GitHub のアカウント名と PR URL、コミット SHA、端末構成、外付け SSD のボリューム名とパスが含まれます。テストの再実行、GUI の目視確認、外部への転送は行っていません。
