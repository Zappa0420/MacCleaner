---
date: 2026-12-12
title: システムが守っていて消せない項目を検出から外す
branch: fix-skip-protected-items
status: IMPLEMENTING
review_cycles: 2
max_review_cycles: 3
related_files:
  - maccleaner/scanners.py
related_memory: []
pr_url: https://github.com/Zappa0420/MacCleaner/pull/9
head_sha: 365170f
review_artifact: tasks/reviews/20261212_124219_skip-protected-items_cycle1_codex.md
open_blockers: 0
open_should_fix: 1
---

<!-- HANDOFF:BEGIN (auto-generated; do not edit) -->
## 引き継ぎ
- 状態: IMPLEMENTING（レビューサイクル 2/3）
- ブランチ: fix-skip-protected-items
- PR: https://github.com/Zappa0420/MacCleaner/pull/9 / head: 365170f
- 未解決の指摘: blocker 0 / should-fix 1（詳細: tasks/reviews/20261212_124219_skip-protected-items_cycle1_codex.md）
- 次のアクション: 実装と検証を進め、PRを作成する
<!-- HANDOFF:END -->

# 消せない項目の除外

## 目的

ユーザーの報告: 一時ファイルの消去で「利用中のものは消せない」エラーが出た。原因を調べて見直す。

## 原因

実行ログでは、消去 14,042 件のうち 19 件が `Operation not permitted` で失敗していた。19 件はすべて一時フォルダ直下の
サービス名のフォルダ（`AUHostingService`、`talagent` など）で、システムが「消せない」印（`SF_NOUNLINK`）と
`com.apple.rootless` 属性を付けて守っている。利用者の権限では消せないため、何度実行しても失敗する。

## 対応

- 検出の時点で、消せない印（`UF_IMMUTABLE`・`SF_IMMUTABLE`・`UF_NOUNLINK`・`SF_NOUNLINK`・`SF_RESTRICTED`）が
  付いた項目を対象から外す。フォルダの中に 1 つでも含まれていれば、フォルダごと外す
- ルーター（Ollama）への依頼は省略した（原因と対応が実行ログから確定しており、設計の余地がないため）

## 受け入れ条件

- [x] 消せない印の付いた項目が検出結果に出ない（ファイル、フォルダ、フォルダの中の 1 件）
- [x] 実機で、失敗した 19 件が検出されなくなる

## 検証結果（実装担当）

- Python のテスト 52 件成功（3.13 と 3.9）。印を付けたファイル・フォルダを使うテストを 2 件追加
- 実機の一時フォルダをスキャンし、19 件が出なくなったことを確認（検出 0 件）
- 対象外: 印は付いていないが、他のプロセスが開いているファイル。開いていても消去は成功するため、今回の失敗の原因ではない

## レビュー cycle 0 の対応（Codex、should-fix 2 件）

成果物: `tasks/reviews/20261212_124219_skip-protected-items_cycle0_codex.md`

1. 追加したテストが `os.chflags` のない環境で失敗する → 判定そのものは stat の結果を模した値で確かめるテストを追加し、
   実際に印を付けるテストは `chflags` がある環境に限定
2. 変更できない印の付いたフォルダの中のログが候補に残る → ログの探索でそのフォルダの配下を探さない。
   加えて、すべての種類で「項目を入れているフォルダ」の印も確認する。テストを追加

再確認: Python 54 件成功（3.13 と 3.9）。

## レビュー cycle 1 の対応（Codex、should-fix 1 件）

成果物: `tasks/reviews/20261212_124219_skip-protected-items_cycle1_codex.md`

- 指摘: 実際に印を付けるテストが `chflags` のない環境ではすべて飛ばされ、スキャンが判定を呼ばなくなっても気づけない
- 対応: `os.lstat` の結果に印が付いているように見せるテストを追加（印の付いたファイル、印の付いた子を含むフォルダ、
  印の付いたフォルダの中のログ）。判定を無効にするとこのテストが失敗することを確認した

再確認: Python 55 件成功（3.13 と 3.9）。
