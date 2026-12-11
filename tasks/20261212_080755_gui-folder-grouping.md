---
date: 2026-12-12
title: GUI でフォルダ毎にまとめて表示・選択・削除できるようにする
branch: feat-gui-folder-grouping
status: IMPLEMENTING
review_cycles: 3
max_review_cycles: 3
related_files:
  - gui/Package.swift
  - gui/Sources/MacCleanerCore/Tree.swift
  - gui/Sources/MacCleanerApp/Model.swift
  - gui/Sources/MacCleanerApp/ContentView.swift
  - gui/Tests/MacCleanerCoreTests/TreeTests.swift
  - maccleaner/scanners.py
  - maccleaner/cli.py
  - tests/test_maccleaner.py
  - README.md
related_memory: []
pr_url: https://github.com/Zappa0420/MacCleaner/pull/2
head_sha: 1131669
review_artifact: tasks/reviews/20261212_080755_gui-folder-grouping_cycle2_codex.md
open_blockers: 0
open_should_fix: 1
---

<!-- HANDOFF:BEGIN (auto-generated; do not edit) -->
## 引き継ぎ
- 状態: IMPLEMENTING（レビューサイクル 3/3）
- ブランチ: feat-gui-folder-grouping
- PR: https://github.com/Zappa0420/MacCleaner/pull/2 / head: 1131669
- 未解決の指摘: blocker 0 / should-fix 1（詳細: tasks/reviews/20261212_080755_gui-folder-grouping_cycle2_codex.md）
- 次のアクション: 実装と検証を進め、PRを作成する
<!-- HANDOFF:END -->

# GUI: フォルダ毎のグループ表示

## 目的

ファイルだけが並ぶと、どこの何のファイルか判断しづらい。一覧をフォルダの階層で表示し、
フォルダ単位でも項目単位でも選択してゴミ箱へ移せるようにする。

## Ollama 計画の要約

- ルーターには依頼文のみ送信（`repository_context.included: false`）
- 担当: 設計=ollama／実装=claude／検証・レビュー=codex（Read-Only）
- 要件: フォルダ階層のツリー表示、フォルダ単位と項目単位の選択、削除前の確認

## 受け入れ条件

- [x] 検出項目がフォルダの階層（ツリー）で表示され、各項目は所属するフォルダの下に並ぶ
- [x] フォルダの行に、配下の件数・合計サイズ・最新の更新日が表示される
- [x] フォルダのチェックで配下すべてを選択・解除でき、一部だけ選択中であることが分かる
- [x] 項目単位の選択も引き続きできる
- [x] 絞り込み・並べ替え・確認ダイアログ・ゴミ箱への移動は従来どおり動く
- [x] ツリーの組み立てと集計の単体テスト（`swift test`）が通る

## 前提

- 中間のフォルダが 1 つの子フォルダしか持たない場合は 1 行にまとめる（例: `com.example/2026/12`）
- 移動するのは検出された項目だけで、フォルダ自体は残す（検出条件を満たさないファイルを巻き込まないため）
- 階層表示に SwiftUI の `DisclosureTableRow` を使うため、アプリの対応 OS を macOS 14 以上に上げる（CLI は従来どおり）

## 対象外

- 完全削除モード（ルーター案にあったが、ゴミ箱経由のみとする既存方針を維持）
- 階層なしの一覧との表示切り替え
- スキャン範囲や検出条件の変更

## 作業方針

- 実装（claude）: ツリーの組み立てを `MacCleanerCore` に分けてテストし、アプリの一覧を階層表示に替える
- レビュー（codex）: PR 作成後、送信範囲の承認を得てから実施

## 作業中の追加依頼（2026-12-12）

1. フォルダを機能・アプリで区分できるなら、その視点でのまとめ方も良い
2. 削除で悪影響が想定されるもの・消して問題ないもの・判断できないものを色分け表示したい

### 受け入れ条件（追加）

- [x] まとめ方を「アプリ・機能別」と「フォルダ別」で切り替えられる
- [x] アプリ・機能別では、ログ・キャッシュ・設定が所有アプリごとにまとまり、推定できないものは「分類なし」に入る
- [x] 各項目に「問題なし／判断できない／悪影響の可能性」の区分が付き、色で表示される
- [x] フォルダやアプリの行は、配下で最も注意が必要な区分を表示する
- [x] 初期状態でチェックが付くのは「問題なし」の項目だけ

### 方針

- 影響の区分は検出本体（Python の `assess`）で決め、`scan --json` の `risk` / `risk_note` で GUI に渡す
- 所有アプリは、`~/Library/Logs`・`Caches` 直下の名前と設定ファイル名から推定し、
  バンドル ID ならインストール済みアプリに解決する（ヘルパーは本体にまとめる）
- 一時ファイルは所有者の手がかりがないため「分類なし」

## 検証結果（実装担当）

- `python3 -m unittest discover -s tests`: 21 件成功（区分のテストを追加）
- `swift test --package-path gui`: 12 件成功（階層、連結、集計、並べ替え、チェック状態、アプリ別、区分）
- `sh gui/build-app.sh` でビルド成功。`open -g` で起動し、スキャン完了後もプロセスが動作し続け、
  クラッシュ記録がないことを確認
- 画面表示（階層の開閉、色、切り替え）と GUI からの移動操作は目視未確認

## レビュー cycle 0 の対応（Codex、should-fix 4 件）

成果物: `tasks/reviews/20261212_080755_gui-folder-grouping_cycle0_codex.md`（送信の承認範囲も同ファイルに記録）

1. グループ間で行の識別子が重なる → 行の識別子にグループを含め、パスは `Node.path` に分けた。テストを追加
2. 検索時に一致項目が閉じた階層に隠れる → 検索中はすべての階層を開いて表示し、開閉の記録は変えない
3. アプリ名のフォルダとバンドル ID が別グループになる → 名前が一致する `.app` があれば同じアプリにまとめる
4. 古い一時ファイルを「問題なし」としていた → 一時ファイルはすべて「判断できない」とし、理由に経過日数を示す

再確認: Python 21 件・Swift 12 件成功、ビルド成功、起動してスキャン後も動作（クラッシュ記録なし）。
修正 2・3 は画面と実環境に依存するため自動テストはなく、目視未確認。

## レビュー cycle 1 の対応（Codex、should-fix 1 件）

成果物: `tasks/reviews/20261212_080755_gui-folder-grouping_cycle1_codex.md`。前回の 3 件は解消を確認済み。

- アプリ名での解決がサブフォルダ内のアプリを見つけられず、同名のアプリが複数あると先に見つけた方へ割り当てていた →
  `/Applications`・`~/Applications` の直下と 1 つ下のフォルダを調べ、1 つに決まるときだけ採用する。
  バンドル ID から解決した場合と同じ識別子になるようパスを実体に直す。テストを追加

再確認: Python 21 件・Swift 13 件成功、ビルド成功。

## レビュー cycle 2 の対応（Codex、should-fix 1 件）

成果物: `tasks/reviews/20261212_080755_gui-folder-grouping_cycle2_codex.md`。前回の指摘は解消を確認済み。

- 同じアプリを指すリンクが別の場所にあると 2 候補に数え、まとめられなかった →
  候補をリンクの実体にそろえてから 1 つに決まるか判定する。テストを追加
- 実装担当の判断: 害はグループが分かれるだけで削除の安全性には影響しないが、修正が小さいため対応した

再確認: Swift 13 件成功。
