# レビュー成果物: PR #2 cycle 0（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/2
- head SHA: bfe49d3（資料の差分。1bc6af2 との違いはタスク記録のみ）
- packet_bytes: 95021
- 送信範囲: PR の差分、関連ファイル `gui/Sources/MacCleanerCore/Tree.swift`・`gui/Sources/MacCleanerApp/ContentView.swift`、タスク記録、概要。メモリは除外
- 結果: should-fix 4 件

以下は Codex の出力（原文）。

## MacCleaner PR #2 レビュー

サイクル 0/3 · head `1bc6af266147bc27cd356b9786cb5d0e7dd6833b` · [PR #2](https://github.com/Zappa0420/MacCleaner/pull/2)

1. **`should-fix` · `gui/Sources/MacCleanerCore/Tree.swift:163`** — アプリ別表示で、別々のグループに同じパスのフォルダ行があると、右クリックで別アプリの項目にチェックが付き、その項目がゴミ箱への移動対象になります。たとえば異なるアプリの設定ファイルが `~/Library/Preferences` にあると、両グループに同じ ID のフォルダ行ができ、`result[node.id] = node` が先に登録した行を上書きします。開閉状態も同じ ID を共有します。表示行の ID に所有者グループを含め、Finder 用のパスと移動対象のパスは別に保持してください。

2. **`should-fix` · `gui/Sources/MacCleanerApp/Model.swift:103`** — 初期状態のアプリ別表示で検索すると、一致した項目が閉じたグループの中に隠れ、検索結果を確認するには手動で階層を開く必要があります。検索時はツリーを再構築しますが、開閉状態は更新しません。検索中は一致項目までの祖先を開き、検索解除時に元の開閉状態へ戻してください。

3. **`should-fix` · `gui/Sources/MacCleanerApp/Model.swift:51`** — 同じアプリのログが `Google Chrome`、キャッシュが `com.google.Chrome` という名前で検出されると、ログとキャッシュが別グループに分かれ、アプリ単位でまとめて選択できません。`resolveOwner` はバンドル ID 候補だけを照合し、フォルダ名はそのままグループ名に使います。インストール済みアプリの名前に一意に一致するフォルダ名も、バンドル ID で解決した場合と同じアプリ識別子に紐付けてください。

4. **`should-fix` · `maccleaner/scanners.py:61`** — 長時間起動しているアプリが、最後の更新から 7 日以上経った一時ファイルを引き続き読み込む場合、そのファイルが「問題なし」と表示されて自動でチェックされ、移動後にアプリが元のパスから読み込めなくなる可能性があります。`assess` が受け取る経過日数は更新時刻に基づきます。経過日数だけで判断する一時ファイルは「判断できない」とし、判定理由には最終更新からの経過日数を示してください。

提示されたパケットを静的に確認しました。明白な認証情報や実際の LAN アドレスは見当たりませんでした。テストの再実行と GUI 操作の確認は未実施です。
