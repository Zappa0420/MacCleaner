# レビュー成果物: PR #13 cycle 0（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/13
- head SHA: a45e549
- packet_bytes: 120271（2 つに分けて送信。Python 側 54091、Swift 側 66180）
- 送信範囲: PR の差分（Python 側: `maccleaner/`・`tests/`・`README.md`。Swift 側: `gui/` とタスク記録）とタスク記録。
  差分だけで予算（100000）を超えるため分割した。関連ファイルの全文、「Project overview」の本文、メモリは除外
- 結果: should-fix 4 件（Python 側 2 件、Swift 側 2 件）

## Python 側（Codex の出力、原文）

レビューサイクル 0（PR #13、head `a45e54932af5b4d0cfe39dc6b7dd24420da66e97`）。[PR #13](https://github.com/Zappa0420/MacCleaner/pull/13)

1. **`should-fix` — `maccleaner/runlog.py:44`**  
   `_LOG_NAME_RE.match(name)` の正規表現は末尾に `$` を使っているため、`20200101_000000_scan_1.jsonl\n` のように拡張子の後ろに改行がある通常ファイルも一致し、保持期限を過ぎると自動削除されます。ログ名の形式に合わないファイルを残す受け入れ条件に反します。ファイル名全体を `fullmatch()` で照合し、末尾に改行があるファイルが整理後も残ることをテストしてください。

2. **`should-fix` — `maccleaner/scanners.py:201`**  
   `tree_stats()` は最初に調べられない子を見つけると、その時点で走査を終えます。たとえば、キャッシュ内で使用中のソケットを権限のないサブフォルダより先に処理すると、そのフォルダが結果にもログにも現れず、集計も増えません。削除候補から外す判定を維持しつつ、通知収集が有効な場合は残りの兄弟も調べてください。

GUI 側はパケットに Swift の差分が含まれていないため、スキャン後の通知と、過去の実行を選んで消去項目・読めなかった場所を確認する経路はレビュー未完了です。確認には、スキャン結果のデコードと通知表示、動作ログ一覧・詳細の実装、および対応する Swift テストの差分が必要です。

## Swift 側（Codex の出力、原文）

## MacCleaner PR #13 レビュー · サイクル 0

Head SHA `a45e54932af5b4d0cfe39dc6b7dd24420da66e97`  
[PR #13](https://github.com/Zappa0420/MacCleaner/pull/13)

1. **should-fix** · `maccleaner/refs.py`（該当行はパケット未収録）  
   タスクの「既知の残り」にあるとおり、`/Applications` などのアプリ一覧を取得できなかった場合、そのパスがスキャン後の表示にも実行ログにも残らず、利用者は読み取り失敗を確認できません。アプリ一覧の取得に失敗したときも既存の `unreadable` 集計に渡し、存在しない場所は除外してください。

2. **should-fix** · `gui/Sources/MacCleanerApp/LogView.swift:83`  
   読めなかった場所が 200 件を超えるスキャンでは、CLI は超過分を `unreadable_more` に件数だけ記録しますが、詳細画面は「全件はログのファイルにあります」と案内するため、利用者はログを開いても残りのパスを確認できません。ファイルには記録済みで画面表示を省略した件数と、件数だけ記録した分を区別して案内してください。

**確認保留**  
パケットには Python 側の差分とテストが含まれていません。ログ整理で名前の形が合わないファイルやリンクを保持すること、既存の `scan --json` が配列を返すこと、読み取り失敗が CLI から GUI と実行ログの両方に渡ることを確認するため、`maccleaner/scanners.py`、`maccleaner/refs.py`、`maccleaner/cli.py`、`maccleaner/runlog.py` と関連テストの差分を含むパケットが必要です。
