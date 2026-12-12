# レビュー成果物: PR #5 cycle 0（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/5
- head SHA: c0f5328（資料の差分。0df20ab との違いはタスク記録のみ）
- packet_bytes: 53376
- 送信範囲: PR の差分、関連ファイル `maccleaner/trash.py`・`maccleaner/cli.py`、タスク記録、
  資料作成ツールが既定で付ける「Project overview」（開発環境の構成の説明）。メモリは除外
- 結果: blocker 1 件、should-fix 3 件

以下は Codex の出力（原文）。

## MacCleaner PR #5 レビュー結果

サイクル `0/3` · head `0df20ab952ce5348b8370e3d8ec786f5ec097a5d` · [PR #5](https://github.com/Zappa0420/MacCleaner/pull/5)

1. **blocker — 許可範囲の検査と完全消去が別々にパスを解決する**（`maccleaner/trash.py:115–119, 133–134`）  
   `_check()` の後に親ディレクトリがシンボリックリンクへ置き換わると、`os.unlink(path)` や `shutil.rmtree(path)` が許可範囲外の項目を消去し得ます。検証済みのルートからシンボリックリンクをたどらずに親ディレクトリを開き、そのディレクトリのファイル記述子を基準に消去してください。

2. **should-fix — CLI が確認待ちの前に取得した検出結果で消去する**（`maccleaner/cli.py:185–197`）  
   プロンプトを表示したまま待つ間にアプリが同じパスのキャッシュを新しく作り直すと、保持日数を満たさない新しいキャッシュまで消去されます。承認後に再スキャンし、承認時の候補のうち、再検出されて同一項目と確認できたものだけを消去してください。

3. **should-fix — CLI の `--yes` で完全消去の確認を省略できる**（`maccleaner/cli.py:180–187`）  
   既存の `clean --yes` を使う自動化に `--permanent` を追加すると、警告への応答なしで全検出項目が完全に消去されます。通常の CLI では `--permanent --yes` の併用を拒否し、GUI が確認後に使う `--select-stdin` 連携と区別してください。通常の完全消去プロンプトには「問題なし」以外の件数も表示してください。

4. **should-fix — GUI の確認ボタンの色が移動と消去で区別されていない**（`gui/Sources/MacCleanerApp/ContentView.swift:49–62`）  
   両方の確定ボタンに `.destructive` が指定されており、利用者は確認画面の色で操作を見分けられません。完全消去の確定ボタンに破壊的操作のスタイルを割り当て、擬似ホームで移動・消去・キャンセルの各操作を確認してください。

提示パケットの静的レビューです。テストの再実行と GUI の実機操作は未実施です。パケット内に明らかな認証情報は見当たりませんでした。
