# レビュー成果物: PR #13 cycle 1（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/13
- head SHA: fe27df4（1f861f4 からの増分）
- packet_bytes: 46932
- 送信範囲: 増分の差分、前回の成果物、タスク記録。関連ファイルの全文、「Project overview」の本文、メモリは除外
- 結果: should-fix 2 件（前回の 4 件は解消）

以下は Codex の出力（原文）。

## MacCleaner PR #13 再レビュー（サイクル 1）

対象はパケットの作業ツリー差分です。タスク差分に記載された head SHA は `fe27df4` です。[PR #13](https://github.com/Zappa0420/MacCleaner/pull/13)

### 指摘

1. **`should-fix` — `gui/Sources/MacCleanerApp/Model.swift:377`**  
   読めなかった場所が 200 件を超え、指定した外付けディスク配下の失敗が保持上限の後に見つかると、`needsAlert` にそのパスが渡らず、指定先を読めなかった場合の自動警告が出ません。全件を集計する段階で指定先に該当する失敗の有無を記録し、その値を GUI に渡してください。指定先の失敗が 201 件目に初めて現れるケースをテストに追加してください。

2. **`should-fix` — `maccleaner/refs.py:114`**  
   外付けディスク上の launchd フォルダが `os.scandir` で開けた直後に取り外され、続く `root.glob("*.plist")` で列挙に失敗すると、その場所が通知にもログにも残りません。`with os.scandir(root): pass` はディレクトリを開くだけで、実際の列挙時に起きるエラーを拾えません。`*.plist` の抽出を単一の列挙で行い、その列挙で発生した `OSError` を `_note` に渡してください。

### 前回の指摘

前回の 4 件は、提示差分上で修正を確認しました。末尾に改行があるログ名は `fullmatch` で除外され、`tree_stats` は通知収集時に残りの子も調べます。アプリ一覧の取得失敗は `Notices` に渡され、ログ詳細では画面上で省略した行と件数だけを記録した分が区別されています。テストの実行結果はパケット内の実装担当者の記録に基づきます。
