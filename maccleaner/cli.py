"""コマンドライン入口。scan は検出のみ、clean は確認のうえゴミ箱へ移す。"""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path
from typing import Callable, TextIO

from . import __version__
from .config import CATEGORIES, CATEGORY_LABELS, Settings
from .runlog import RunLog, list_logs
from .scanners import RISK_LABELS, RISK_SAFE, Item, Notices, scan
from .trash import delete_many, move_many, resolve_anchors

_PREVIEW_ROWS = 10  # --all を付けないときにカテゴリごとに表示する件数
_UNREADABLE_ROWS = 20  # scan の表示で、読めなかった場所を何件まで出すか
_COMMAND_LABELS = {"scan": "スキャン", "clean": "削除"}


def _format_size(size: int) -> str:
    value = float(size)
    for unit in ("B", "KB", "MB", "GB"):
        if value < 1024 or unit == "GB":
            return f"{value:.0f} {unit}" if unit == "B" else f"{value:.1f} {unit}"
        value /= 1024
    return f"{value:.1f} GB"


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="maccleaner",
        description="macOS の不要ファイルを検出し、確認のうえゴミ箱へ移します。",
    )
    parser.add_argument("--version", action="version", version=f"maccleaner {__version__}")
    sub = parser.add_subparsers(dest="command", required=True)

    def add_common(p: argparse.ArgumentParser) -> None:
        p.add_argument("-c", "--category", action="append", choices=CATEGORIES,
                       help="対象カテゴリ（複数指定可。省略時はすべて）")
        p.add_argument("--log-days", type=int, default=7, help="ログの保持日数（既定 7）")
        p.add_argument("--tmp-days", type=int, default=3, help="一時ファイルの保持日数（既定 3）")
        p.add_argument("--cache-days", type=int, default=30, help="キャッシュの保持日数（既定 30）")
        p.add_argument("--orphan-days", type=int, default=30,
                       help="未参照の設定ファイルを対象にするまでの日数（既定 30）")
        p.add_argument("--no-spotlight", action="store_true",
                       help="Spotlight によるアプリの追加確認を行わない")
        p.add_argument("--all", action="store_true", help="検出した項目をすべて表示する")
        p.add_argument("--exclude", action="append", default=[], metavar="場所",
                       help="検出から外すフォルダやディスク（複数指定可）")
        p.add_argument("--mac-files-in", action="append", default=[], metavar="場所",
                       help="Mac 特有のファイル（.DS_Store と ._ で始まるファイル）を探すフォルダやディスク"
                            "（複数指定可。指定しなければ探さない）")

    p_scan = sub.add_parser("scan", help="検出だけを行う（何も変更しない）")
    add_common(p_scan)
    p_scan.add_argument("--json", action="store_true", help="結果を JSON で出力する")
    p_scan.add_argument("--report", action="store_true",
                        help="--json と併用し、検出結果に読めなかった場所と実行ログのパスを加えたオブジェクトで出力する")

    p_clean = sub.add_parser("clean", help="検出した項目を確認のうえゴミ箱へ移す")
    add_common(p_clean)
    p_clean.add_argument("-y", "--yes", action="store_true",
                         help="確認を省略する（定期実行など自動化用）")
    p_clean.add_argument("--permanent", action="store_true",
                         help="ゴミ箱へ移さず、今すぐ完全に消去する（元に戻せません）")
    p_clean.add_argument("--select-stdin", action="store_true",
                         help="標準入力の JSON 配列にあるパスだけを対象にする（GUI 用。--yes が必要）")
    p_clean.add_argument("--json", action="store_true", help="結果を JSON で出力する")

    p_logs = sub.add_parser("logs", help="実行ログの一覧を新しい順に表示する")
    p_logs.add_argument("--json", action="store_true", help="結果を JSON で出力する")
    return parser


def _apply_args(settings: Settings, args: argparse.Namespace) -> None:
    for name in ("log_days", "tmp_days", "cache_days", "orphan_days"):
        value = getattr(args, name)
        if value < 1:
            # 0 日以下を許すと「今使っているファイル」まで対象になるため拒否する
            raise SystemExit(f"--{name.replace('_', '-')} は 1 以上を指定してください")
        setattr(settings, name, value)
    if args.no_spotlight:
        settings.use_spotlight = False
    settings.excludes = [_absolute(value, "--exclude") for value in args.exclude]
    settings.mac_targets = [_absolute(value, "--mac-files-in") for value in args.mac_files_in]
    for target in settings.mac_targets:
        if not target.is_dir():
            raise SystemExit(f"--mac-files-in: フォルダが見つかりません: {target}")


def _absolute(value: str, option: str) -> Path:
    """オプションで受け取った場所を絶対パスにする（~ は展開する）。空は受け付けない。"""
    if not value.strip():
        raise SystemExit(f"{option}: 場所を指定してください")
    return Path(os.path.abspath(os.path.expanduser(value)))


def _print_report(items: list[Item], show_all: bool, out: TextIO) -> None:
    if not items:
        print("不要ファイルは見つかりませんでした。", file=out)
        return
    for category in CATEGORIES:
        group = [i for i in items if i.category == category]
        if not group:
            continue
        total = sum(i.size for i in group)
        print(f"\n■ {CATEGORY_LABELS[category]}: {len(group)} 件 / {_format_size(total)}", file=out)
        ordered = sorted(group, key=lambda i: i.size, reverse=True)
        shown = ordered if show_all else ordered[:_PREVIEW_ROWS]
        for item in shown:
            print(f"  {_format_size(item.size):>10}  [{RISK_LABELS[item.risk]}] {item.path}"
                  f"  ({item.reason})", file=out)
        if len(shown) < len(ordered):
            print(f"  … ほか {len(ordered) - len(shown)} 件（--all ですべて表示）", file=out)
    print(f"\n合計: {len(items)} 件 / {_format_size(sum(i.size for i in items))}", file=out)


def _item_record(item: Item) -> dict:
    return {"category": item.category, "path": str(item.path), "size": item.size,
            "mtime": item.mtime, "reason": item.reason, "risk": item.risk,
            "risk_note": item.risk_note}


def _read_selection(stdin: TextIO) -> set[str]:
    """標準入力から、対象にするパスの JSON 配列を読む。形式が違えば SystemExit。"""
    try:
        data = json.load(stdin)
    except ValueError as exc:
        raise SystemExit(f"--select-stdin: JSON を読めません: {exc}")
    if not isinstance(data, list) or not all(isinstance(p, str) for p in data):
        raise SystemExit("--select-stdin: パスの文字列の配列を渡してください")
    return set(data)


def _scan_logged(settings: Settings, categories: tuple[str, ...],
                 log: RunLog) -> tuple[list[Item], Notices]:
    """スキャンし、読めなかった場所を実行ログへ書く。上限を超えて保持しなかった分は件数だけ書く。"""
    # 利用者が指定した探す場所（--mac-files-in）の失敗は、保持上限の後でも件数で分かるようにする
    notices = Notices(watch=settings.mac_targets)
    items = scan(settings, categories, notices=notices)
    for entry in notices.items:
        log.write("unreadable", path=entry["path"], message=entry["message"])
    if notices.overflow:
        log.write("unreadable_more", count=notices.overflow)
    return items, notices


def _print_unreadable(notices: Notices, err: TextIO) -> None:
    if not notices.total:
        return
    print(f"読めなかった場所: {notices.total} 件", file=err)
    for entry in notices.items[:_UNREADABLE_ROWS]:
        print(f"  {entry['path']}（{entry['message']}）", file=err)


def _run_logs(settings: Settings, as_json: bool, out: TextIO) -> int:
    """logs サブコマンド。一覧を出すだけで、ログは作らない（RunLog を使わない）。"""
    logs = list_logs(settings.log_dir)
    if as_json:
        json.dump({"dir": str(settings.log_dir),
                   "files": [{"name": log.name, "path": str(log.path), "command": log.command,
                              "time": log.time.strftime("%Y-%m-%dT%H:%M:%S"), "size": log.size}
                             for log in logs]},
                  out, ensure_ascii=False, indent=2)
        print(file=out)
        return 0
    if not logs:
        print("実行ログはありません。", file=out)
    for log in logs:
        print(f"{log.time.strftime('%Y-%m-%d %H:%M:%S')}  {_COMMAND_LABELS[log.command]}  "
              f"{_format_size(log.size):>8}  {log.path}", file=out)
    print(f"保存先: {settings.log_dir}", file=out)
    return 0


def _identity(path: Path) -> tuple[int, int] | None:
    """path の実体を見分ける値（デバイス番号と inode 番号）。調べられなければ None。"""
    try:
        info = os.lstat(path)
    except OSError:
        return None
    return info.st_dev, info.st_ino


def main(argv: list[str] | None = None, settings: Settings | None = None,
         input_fn: Callable[[str], str] = input, out: TextIO | None = None,
         use_system_trash: bool = True, stdin: TextIO | None = None) -> int:
    out = out or sys.stdout
    args = _build_parser().parse_args(argv)

    if os.geteuid() == 0:
        # root では利用者のホームと権限の前提が崩れ、被害範囲も広がるため実行しない
        print("root では実行できません。通常の利用者で実行してください。", file=sys.stderr)
        return 2

    settings = settings or Settings()
    if args.command == "logs":
        return _run_logs(settings, args.json, out)
    _apply_args(settings, args)
    if args.command == "scan" and args.report and not args.json:
        raise SystemExit("--report は --json と併用してください")
    categories = tuple(args.category) if args.category else CATEGORIES

    if args.command == "clean" and args.permanent and args.yes and not args.select_stdin:
        # 完全な消去は元に戻せないため、確認なしでの一括実行は受け付けない
        # （--select-stdin は、GUI が画面で確認を取ったうえで項目を指定する経路）
        raise SystemExit("--permanent と --yes は同時に指定できません。確認に答えて実行してください")

    selection: set[str] | None = None
    if args.command == "clean" and args.select_stdin:
        if not args.yes:
            # 標準入力を選択の受け渡しに使うため、対話での確認はできない
            raise SystemExit("--select-stdin には --yes が必要です")
        selection = _read_selection(stdin or sys.stdin)

    log = RunLog(settings, args.command)
    try:
        # 消去の起点はスキャンの前に確定し、消去まで同じものを使う
        anchors = resolve_anchors(settings)
        items, notices = _scan_logged(settings, categories, log)
        skipped: list[str] = []
        if selection is not None:
            # 渡されたパスをそのまま信用せず、今回のスキャンでも検出されたものだけを対象にする
            skipped = sorted(selection - {str(i.path) for i in items})
            items = [i for i in items if str(i.path) in selection]
        # 検出した時点の実体の控え。確認の後と、消去の直前に比べ直す
        identities = {item.path: _identity(item.path) for item in items}
        log.write("scan", categories=list(categories), count=len(items),
                  total_size=sum(i.size for i in items))
        for item in items:
            log.write("found", **_item_record(item))

        if args.command == "scan":
            if args.json and args.report:
                json.dump({"items": [_item_record(i) for i in items], "unreadable": notices.items,
                           "unreadable_total": notices.total,
                           "unreadable_in_targets": notices.watched_total,
                           "log": str(log.path) if log.path else None},
                          out, ensure_ascii=False, indent=2)
                print(file=out)
            elif args.json:
                # 互換のため、--report なしは今までどおり配列だけを出す
                json.dump([_item_record(i) for i in items], out, ensure_ascii=False, indent=2)
                print(file=out)
            else:
                _print_report(items, args.all, out)
                _print_unreadable(notices, sys.stderr)
                if log.path:
                    print(f"実行ログ: {log.path}", file=out)
                else:
                    print("注意: 実行ログを作成できませんでした。", file=sys.stderr)
            return 0

        # ---- clean ----
        as_json = args.json
        permanent = args.permanent
        errors = [{"path": p, "message": "現在は削除対象として検出されないため、処理しませんでした"}
                  for p in skipped]
        for entry in errors:
            log.write("skipped", **entry)
        if not as_json:
            _print_report(items, args.all, out)
        if not items:
            if as_json:
                json.dump({"moved": 0, "failed": len(errors), "size": 0, "errors": errors,
                           "permanent": permanent,
                           "log": str(log.path) if log.path else None,
                           "unreadable": notices.items, "unreadable_total": notices.total,
                           "unreadable_in_targets": notices.watched_total},
                          out, ensure_ascii=False)
                print(file=out)
            return 1 if errors else 0
        if log.path is None:
            # 監査証跡を残せない状態では削除しない
            print("実行ログを作成できないため、削除を中止しました。", file=sys.stderr)
            return 1
        if not args.yes:
            try:
                risky = sum(1 for i in items if i.risk != RISK_SAFE)
                warning = f"「問題なし」以外の項目が {risky} 件含まれています。" if risky else ""
                question = (f"\n上記 {len(items)} 件を完全に消去しますか？元に戻せません。{warning} [y/N]: "
                            if permanent else
                            f"\n上記 {len(items)} 件をゴミ箱へ移動しますか？ [y/N]: ")
                answer = input_fn(question)
            except EOFError:
                answer = ""
            if answer.strip().lower() not in ("y", "yes"):
                log.write("cancelled")
                print("中止しました。何も変更していません。", file=out)
                return 0
            # 確認を待っている間に状況が変わっていることがある（アプリがキャッシュを作り直すなど）。
            # 答えを受けた時点でもう一度スキャンし、今も検出され、かつ確認した時と同じ実体
            # （同じパスに別のファイルが置き直されていない）の項目だけを処理する
            rescanned, notices = _scan_logged(settings, categories, log)
            still_found = {str(i.path) for i in rescanned
                           if i.path in identities and identities[i.path] is not None
                           and _identity(i.path) == identities[i.path]}
            for item in items:
                if str(item.path) not in still_found:
                    entry = {"path": str(item.path),
                             "message": "確認の間に状態が変わったため、処理しませんでした"}
                    errors.append(entry)
                    skipped.append(str(item.path))
                    log.write("skipped", **entry)
                    print(f"対象外: {item.path}（{entry['message']}）", file=sys.stderr)
            items = [i for i in items if str(i.path) in still_found]

        moved = failed = freed = 0
        by_path = {item.path: item for item in items}
        paths = [i.path for i in items]
        known = {path: ident for path, ident in identities.items() if ident is not None}
        results = (delete_many(paths, settings, anchors, known) if permanent
                   else move_many(paths, settings, use_system_trash))
        for path, method, error in results:
            if error is not None:
                failed += 1
                log.write("error", path=str(path), message=error)
                errors.append({"path": str(path), "message": error})
                if not as_json:
                    print(f"失敗: {error}", file=sys.stderr)
                continue
            moved += 1
            freed += by_path[path].size
            log.write("deleted" if permanent else "trashed", method=method,
                      **_item_record(by_path[path]))
        failed += len(skipped)
        log.write("done", moved=moved, failed=failed, size=freed, permanent=permanent)
        if as_json:
            # moved は処理できた件数（ゴミ箱への移動、または消去）
            # unreadable は最後のスキャン（確認後に再スキャンした場合はそちら）で読めなかった場所
            json.dump({"moved": moved, "failed": failed, "size": freed, "errors": errors,
                       "permanent": permanent, "log": str(log.path),
                       "unreadable": notices.items, "unreadable_total": notices.total,
                       "unreadable_in_targets": notices.watched_total},
                      out, ensure_ascii=False)
            print(file=out)
        elif permanent:
            print(f"\n消去: {moved} 件 / {_format_size(freed)}（失敗 {failed} 件）。", file=out)
            print(f"実行ログ: {log.path}", file=out)
        else:
            print(f"\nゴミ箱へ移動: {moved} 件 / {_format_size(freed)}"
                  f"（失敗 {failed} 件）。容量はゴミ箱を空にすると解放されます。", file=out)
            print(f"実行ログ: {log.path}", file=out)
        return 1 if failed else 0
    finally:
        log.close()
