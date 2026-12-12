---
date: 2026-12-12
title: Command Line Tools だけの Mac でも GUI をビルドできるようにする
branch: fix-build-without-xcode
status: DONE
review_cycles: 2
max_review_cycles: 3
related_files:
  - gui/Sources/MacCleanerApp/ContentView.swift
  - gui/Sources/MacCleanerApp/Model.swift
  - gui/setup.sh
related_memory: []
pr_url: https://github.com/Zappa0420/MacCleaner/pull/7
head_sha: 8189d73
review_artifact: tasks/reviews/20261212_121437_fix-build-without-xcode_cycle3_codex.md
open_blockers: 0
open_should_fix: 1
---

<!-- HANDOFF:BEGIN (auto-generated; do not edit) -->
## 引き継ぎ
- 状態: DONE（レビューサイクル 2/3）
- ブランチ: fix-build-without-xcode
- PR: https://github.com/Zappa0420/MacCleaner/pull/7 / head: 8189d73
- 未解決の指摘: blocker 0 / should-fix 1（詳細: tasks/reviews/20261212_121437_fix-build-without-xcode_cycle3_codex.md）
- 次のアクション: 完了（マージはユーザー確認後）
<!-- HANDOFF:END -->

# Command Line Tools だけでのビルド

## 目的

Xcode を選んでいない Mac（開発ツールが Command Line Tools）で `sh gui/build-app.sh` が失敗する（ユーザーの別 PC で発生）。
これを直す。

## 原因

新しい SDK では SwiftUI の `@State` がマクロで、展開に使うプラグイン（`libSwiftUIMacros.dylib`）は Xcode にしか入っていない。
Command Line Tools のプラグインは 2 つ（Observation、Swift）だけで、`@State` を含むコードはコンパイルできない。

## Ollama 計画の要約

- ルーターには依頼文のみ送信
- 担当: 設計=ollama／実装=claude／検証・レビュー=codex（Read-Only）
- 計画は `@StateObject` なども置き換える想定だったが、実際に失敗するのは `@State` の 2 か所だけ
  （`@StateObject`・`@ObservedObject`・`@Published` はマクロではなく、Command Line Tools でも通る）。置き換えは `@State` に限った

## 受け入れ条件

- [x] Command Line Tools のツールチェーンで `swift build -c release` が通る
- [x] Xcode のツールチェーンでもビルドとテストが通る
- [x] 確認ダイアログの動き（ボタンで表示、選ぶと閉じる）を変えない

## 対応

- `ContentView` の `@State`（確認ダイアログ 2 つの表示状態）を `Model` の `@Published` に移した
- README のビルド条件を更新した

## 前提

- `feat-permanent-delete`（PR #5）の上に積んだブランチ。`ContentView.swift` を PR #5 が変更しているため

## 検証結果（実装担当）

- `DEVELOPER_DIR=/Library/Developer/CommandLineTools swift build -c release`: 修正前はユーザーの報告と同じエラーで失敗、修正後は成功
- Xcode のツールチェーン: `swift test` 13 件成功、`sh gui/build-app.sh` 成功
- 未確認: 確認ダイアログの画面での動作、ユーザーの別 PC でのビルド
- 注意: `swift test` は XCTest が要るため、Command Line Tools だけの Mac では実行できない可能性がある（未確認）

## 追加: セットアップ用スクリプト（ユーザーの提案）

- `gui/setup.sh`: ビルドに必要なもの（macOS 14 以上、開発ツール、Swift 5.9 以上、SDK、Python 3.9 以上）を調べ、
  足りなければ入れ方を案内する。開発ツールがなければインストール画面を開く。それ以外は何も変更しない
- 検証: Xcode と Command Line Tools の両方を指定して実行し、すべて OK になることを確認。
  開発ツールがない状態での動作（インストール画面を開く分岐）は未確認

## レビューの対応（追加分、should-fix 1 件）

成果物: `tasks/reviews/20261212_121437_fix-build-without-xcode_cycle1_codex.md`

- 指摘: 開発ツールの選択先が無効な Mac（Xcode を移動・削除した後）では、Command Line Tools が入っていても
  未インストールと判定し、案内どおりにしても直らない
- 対応: 選択先が無効でも Command Line Tools があれば、選択先を切り替えるコマンドを案内する（自動では実行しない）。
  どちらもないときだけインストール画面を開く
- 検証: `xcode-select` の代役を使い、3 つの分岐（正常、選択先が無効、未インストール）の表示と呼び出しを確認

## レビューの対応（再レビュー、should-fix 1 件）

成果物: `tasks/reviews/20261212_121437_fix-build-without-xcode_cycle2_codex.md`

- 指摘: 案内する `sudo` コマンドに動作確認用の環境変数の値がそのまま入るため、空白や特殊文字を含むと、貼り付けたときに意図しない動きになり得る
- 対応: 案内するコマンドは標準の場所に固定し、環境変数は存在の確認にだけ使う
- 検証: 空白と `;` を含む場所を環境変数に指定して実行し、表示されるコマンドが標準の場所のままであることを確認

## ユーザーによる確認（2026-12-12、マージ後）

- 別 PC（Command Line Tools のみ）でのビルド: 成功
