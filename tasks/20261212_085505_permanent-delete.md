---
date: 2026-12-12
title: ゴミ箱を経由せず今すぐ消去する機能を追加
branch: feat-permanent-delete
status: DONE
review_cycles: 4
max_review_cycles: 4
related_files:
  - maccleaner/trash.py
  - maccleaner/cli.py
  - tests/test_maccleaner.py
  - gui/Sources/MacCleanerApp/Backend.swift
  - gui/Sources/MacCleanerApp/Model.swift
  - gui/Sources/MacCleanerApp/ContentView.swift
  - README.md
related_memory: []
pr_url: https://github.com/Zappa0420/MacCleaner/pull/5
head_sha: 4596c36
review_artifact: tasks/reviews/20261212_085505_permanent-delete_cycle4_codex.md
open_blockers: 0
open_should_fix: 2
---

<!-- HANDOFF:BEGIN (auto-generated; do not edit) -->
## 引き継ぎ
- 状態: DONE（レビューサイクル 4/4）
- ブランチ: feat-permanent-delete
- PR: https://github.com/Zappa0420/MacCleaner/pull/5 / head: 4596c36
- 未解決の指摘: blocker 0 / should-fix 2（詳細: tasks/reviews/20261212_085505_permanent-delete_cycle4_codex.md）
- 次のアクション: 完了（マージはユーザー確認後）
<!-- HANDOFF:END -->

# 今すぐ消去する機能

## 目的

ゴミ箱への移動に加えて、選んだ項目をその場で完全に消去できるようにする（ゴミ箱を空にする手間なく容量を空ける）。
これまでの「完全削除はしない」という方針を、利用者の依頼により変更する。

## Ollama 計画の要約

- ルーターには依頼文のみ送信（`repository_context.included: false`）
- 担当: 設計=ollama／実装=claude／検証・レビュー=codex（Read-Only）
- 要件: 今すぐ消去の前に確認を出す、キャンセルで中止、ログを残す、件数が多くても固まらない

## 受け入れ条件

- [x] CLI: `clean --permanent` で、確認の後に検出項目を完全に消去する（ゴミ箱には入らない）。指定しなければ従来どおりゴミ箱へ移す
- [ ] GUI: 「今すぐ消去…」で、元に戻せないことを示す確認の後に、チェックした項目を消去する。キャンセルすると何も変わらない
- [x] 消去でも、ゴミ箱への移動と同じ安全検査を通る（許可された場所の配下だけ、直前の再スキャンで検出されたものだけ、
      リンクの先は消さない）
- [x] 消去した項目と失敗が実行ログに残る
- [x] 既存の動作（ゴミ箱への移動）とテストが変わらず通る

## 前提

- 既定の動作はゴミ箱への移動のまま。消去は毎回明示的に選ぶ
- 消去は元に戻せないため、確認の文言と色を移動と区別する。「問題なし」以外の項目が含まれる場合は件数を示す

## 対象外

- ゴミ箱を空にする操作
- 上書きによる復元不能化（いわゆる安全な消去）。SSD では効果が保証できないため

## 作業方針

- 実装（claude）: 消去の処理を `trash.py` に追加し、CLI と GUI から選べるようにする
- レビュー（codex）: 送信範囲の承認を得てから実施

## 検証結果（実装担当）

- `python3 -m unittest discover -s tests`: 38 件成功（追加 9 件: ファイルとフォルダの消去、許可範囲外の拒否、
  リンクは先を消さない、フォルダ内のリンクをたどらない、リンク経由の範囲外を拒否、CLI の確認・中止・選択・既定動作）
- `swift test --package-path gui`: 13 件成功。ビルド成功、自己診断で起動と一覧表示を確認
- 受け入れ条件 2（GUI の「今すぐ消去…」）は未チェック。ボタンと確認は実装したが、画面での操作は未確認。
  実機のホームに対する消去は実行していない（テストは擬似ホームのみ）

## レビュー cycle 0 の対応（Codex、blocker 1 件・should-fix 3 件）

成果物: `tasks/reviews/20261212_085505_permanent-delete_cycle0_codex.md`（送信範囲も同ファイルに記録）

1. （blocker）検査と消去が別々にパスをたどるため、その間に途中のフォルダがリンクへ差し替えられると範囲外を消し得る →
   許可された場所を起点に 1 階層ずつリンクをたどらずに開き、開いたフォルダを基準に消す。差し替えを再現するテストを追加
2. CLI が確認待ちの前の検出結果で処理していた → 答えを受けた時点で再スキャンし、今も検出される項目だけを処理する
   （ゴミ箱への移動にも適用）。テストを追加
3. `--permanent --yes` で確認なしの完全消去ができた → 併用を拒否する（GUI が使う `--select-stdin` 経由は除く）。
   完全消去の確認に「問題なし」以外の件数を表示する。テストを追加
4. GUI の確認ボタンが移動・消去とも赤だった → 移動は通常のボタン、消去だけ赤にする

再確認: Python 42 件・Swift 13 件成功、ビルド成功。
GUI での移動・消去・キャンセルの操作確認は未実施（指摘 4 の後半）。画面を操作する手段がないため。

## レビュー cycle 1 の対応（Codex、blocker 1 件・should-fix 1 件）

成果物: `tasks/reviews/20261212_085505_permanent-delete_cycle1_codex.md`

1. （blocker）許可された場所そのものや、その上位がリンクに差し替えられると範囲外へ誘導され得る →
   `/` を起点に全階層をリンクをたどらずに開く。リンクを解決するのは起点（ホーム、一時フォルダ）だけで、
   `~/Library/Caches` などの許可された場所は解決しない。差し替えを再現するテストを 2 件追加
   - 影響: 許可された場所自体をリンクにしている環境では「今すぐ消去」は失敗する（ゴミ箱への移動は従来どおり）
2. 再スキャンで同じパスに置き直された別のファイルを見分けていない → 確認の前後でデバイス番号と inode 番号を比べ、
   違えば処理しない。テストを追加
3. （自分で見つけた不具合）cycle 0 の修正で使った `shutil.rmtree(dir_fd=)` は Python 3.11 以降にしかなく、
   3.9 ではフォルダの消去が失敗していた → 自前の処理に置き換えた

再確認: Python 45 件成功（3.13 と 3.9 の両方）。Swift 側は変更なし。

## レビュー cycle 2 の対応（Codex、blocker 1 件・should-fix 1 件）

成果物: `tasks/reviews/20261212_085505_permanent-delete_cycle2_codex.md`

1. （blocker）起点（ホーム、一時フォルダ）を消去のたびに解決し直すため、スキャン後にリンク先が変わると
   新しい場所を起点にしてしまう → スキャンの前に 1 回だけ解決し、消去まで同じ結果を使う。テストを追加
2. 確認後の照合から実際に消すまでの間に置き直され得る → 検出時の控え（デバイス番号と inode 番号）を消去処理まで渡し、
   開いたフォルダを基準に、消す直前に比べ直す。テストを追加
   - 残る範囲: GUI は確認を別プロセス（画面）で取るため、控えは `clean` の再スキャン時点のもの

再確認: Python 47 件成功（3.13 と 3.9）。Swift 側は変更なし。

## レビュー cycle 3 の結果（Codex、最終。blocker 0 件・should-fix 2 件）

成果物: `tasks/reviews/20261212_085505_permanent-delete_cycle3_codex.md`

- 前回の blocker は解消と判定された
- 残り 1: 検出時に実体の控えを取れなかった項目（その瞬間に消えていた等）が、照合なしで消去に進む
- 残り 2: 追加したテストが `delete_many()` を直接呼んでおり、`main()` からの受け渡しを確かめていない
- 修正の上限（3 回）に達したため、自動の修正はここで止め、対応をユーザーの判断に委ねる

## レビュー cycle 3 の対応（ユーザーの判断で上限を 1 回延長）

ユーザーの指示: 2 件とも直し、Codex にもう 1 回確認してもらう。

1. 控えを取れなかった項目は消さず、失敗として記録する。テストを追加
2. `main()` を通すテストを 2 件追加（スキャン直後のホームの差し替え、照合後・消去前の置き直し）。
   CLI が起点と控えを渡さないようにすると 3 件とも失敗することを確認した

再確認: Python 50 件成功（3.13 と 3.9）。

## ユーザーによる確認（2026-12-12、マージ後）

- GUI の画面操作（確認ダイアログ、ゴミ箱へ移動、今すぐ消去）: 問題なし
- このとき、一時フォルダの 19 件が消去に失敗した → `tasks/20261212_124219_skip-protected-items.md` で対応
