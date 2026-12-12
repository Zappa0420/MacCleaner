# レビュー成果物: PR #5 cycle 1（Codex、Read-Only、独立レビュー）

- 対象: https://github.com/Zappa0420/MacCleaner/pull/5
- head SHA: cc7d59c（c0f5328 からの増分）
- packet_bytes: 50962
- 送信範囲: 増分の差分、前回の指摘、関連ファイル `maccleaner/trash.py`・`maccleaner/cli.py`、タスク記録。
  「Project overview」の本文とメモリは除外
- 結果: blocker 1 件、should-fix 1 件

以下は Codex の出力（原文）。

## MacCleaner PR #5 再レビュー

サイクル `1/3`、ベース SHA `c0f5328`。レビュー対象はパケットに収録された作業ツリーの差分です。[PR #5](https://github.com/Zappa0420/MacCleaner/pull/5)

1. **blocker — 許可ルートを開くまでに範囲外へ誘導され得る**（`maccleaner/trash.py:36–41, 131–137`）  
   `_resolve_under_root()` は許可ルート自体を `realpath()` で解決するため、そのルートがリンクに置き換わると、リンク先を許可ルートとして扱い得ます。また、`os.open(real_root, _DIR_FLAGS)` の `O_NOFOLLOW` は末尾の要素にだけ効くため、解決後にルートの祖先がリンクへ変わる場合も防げません。信頼済みの起点から許可ルートまでの全階層を `dir_fd` と `O_NOFOLLOW` で開き、その記述子を基準に対象へ進んでください。回帰テストには許可ルートとその祖先の差し替えも含めてください。

2. **should-fix — 再スキャンで確認済みの項目との同一性を検証していない**（`maccleaner/cli.py:201–211`、`tests/test_maccleaner.py:501–513`）  
   確認待ちの間にアプリが同じパスへ別の古いキャッシュを戻すと、再スキャンにも載るため、利用者が確認した項目とは別のものが消去されます。確認前後で `st_dev`・`st_ino` などの識別情報を照合し、差し替わった項目はスキップしてください。現行テストは更新によって検出対象から外れるケースを検証しているため、差し替え後も検出されるケースを追加してください。

通常 CLI の `--permanent --yes` 拒否とリスク件数の表示は差分で確認しました。GUI の移動ボタンから `.destructive` が外れています。擬似ホームでの移動・消去・キャンセルの画面操作は未確認です。テストの再実行は行っていません。

提示された本文に明らかな認証情報は見当たりません。サイズ報告にある `Project overview` は本文に含まれていないため、実際の共有版に含める場合はその節の点検が残ります。外部送信は行っていません。
