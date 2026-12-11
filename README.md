# MacCleaner

macOS の不要ファイルを検出し、確認のうえゴミ箱へ移す CLI ツールです。
Python 3.10 以上の標準ライブラリだけで動きます（対象: macOS 13 以上）。

## 使い方

```sh
# 検出のみ（何も変更しない）
python3 -m maccleaner scan

# 検出結果を表示し、確認のうえゴミ箱へ移す
python3 -m maccleaner clean

# 確認を省略する（定期実行など自動化用）
python3 -m maccleaner clean --yes
```

主なオプション（`scan` / `clean` 共通）:

| オプション | 内容 |
|---|---|
| `-c, --category {logs,temp,caches,orphans}` | 対象カテゴリ（複数指定可。省略時はすべて） |
| `--log-days N` / `--tmp-days N` / `--cache-days N` / `--orphan-days N` | 保持日数（既定 7 / 3 / 30 / 30） |
| `--no-spotlight` | Spotlight によるアプリの追加確認を行わない |
| `--all` | 検出した項目をすべて表示する（既定はカテゴリごとに上位 10 件） |
| `--json` | `scan` の結果を JSON で出力する |

## 検出するもの

| カテゴリ | 場所 | 条件 |
|---|---|---|
| `logs` ログファイル | `~/Library/Logs` 配下のファイル | 7 日間更新なし |
| `temp` 一時ファイル | 利用者ごとの一時ディレクトリ直下（`/var/folders/.../T`） | 自分の所有物で、配下すべてが 3 日間更新なし |
| `caches` キャッシュ | `~/Library/Caches` 直下 | 配下すべてが 30 日間更新なし |
| `orphans` 参照されない設定ファイル | `~/Library/Preferences/*.plist`、`~/Library/Saved Application State/*.savedState` | 下記の参照判定で参照元がなく、30 日間更新なし |

### 参照判定

設定ファイルの名前（バンドル ID）が次のどれかに当たれば「参照あり」として残します。

- `/Applications`・`/System/Applications`・`/System/Library/CoreServices`・`~/Applications` にあるアプリのバンドル ID
- `~/Library/LaunchAgents`・`/Library/LaunchAgents`・`/Library/LaunchDaemons` の Label
- 上記と接頭辞が一致する名前（ヘルパーや拡張など）
- Spotlight が見つけたアプリ（外付けボリュームなど）

Spotlight で判定できない場合は残します。

## 安全のしくみ

- 削除はゴミ箱への移動だけで、完全削除は行いません。容量はゴミ箱を空にしたときに解放されます
- `clean` は確認に `y` と答えるか、`--yes` を付けたときだけ実行します
- `com.apple.` で始まるものなど Apple 純正の項目は対象外です
- シンボリックリンクはたどりません。ソケットなどを含むディレクトリや読めない項目は対象外です
- 上の表にある場所の配下以外は、内部の検査で移動を拒否します
- root では実行できません。`/System`・`/Library`・`/var/log` などは対象にしません
- 実行ログを書けないときは `clean` を中止します

## 実行ログ

`~/.local/share/maccleaner/logs/` に、実行ごとに JSON Lines 形式で保存します
（検出した項目、ゴミ箱へ移した項目、失敗）。元の場所はこのログで確認できます。

## 制限

- ターミナルに「フルディスクアクセス」がない場合、一部の場所は読めずに対象外になります
- 定期実行は登録しません。必要なら `clean --yes` を launchd などから呼び出してください

## テスト

```sh
python3 -m unittest discover -s tests
```

一時ディレクトリ上の擬似ホームを使うため、実際のホームには触れません。
