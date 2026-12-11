---
date: 2026-12-12
title: ゴミ箱を経由せず今すぐ消去する機能を追加
branch: feat-permanent-delete
status: CODE_REVIEWING
review_cycles: 0
max_review_cycles: 3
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
head_sha: 0df20ab952ce5348b8370e3d8ec786f5ec097a5d
---

<!-- HANDOFF:BEGIN (auto-generated; do not edit) -->
## 引き継ぎ
- 状態: CODE_REVIEWING（レビューサイクル 0/3）
- ブランチ: feat-permanent-delete
- PR: https://github.com/Zappa0420/MacCleaner/pull/5 / head: 0df20ab952ce5348b8370e3d8ec786f5ec097a5d
- 次のアクション: レビュー結果を確認する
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
