"""設定ファイルが「参照されているか」を判定するための識別子の収集。

参照元として扱うもの:
  - インストール済みアプリ（*.app）の CFBundleIdentifier
  - launchd の plist の Label
  - Spotlight が知っているアプリ（外付けボリュームなど既定の場所以外にあるもの）
"""

from __future__ import annotations

import os
import plistlib
import subprocess
from pathlib import Path
from typing import TYPE_CHECKING

from .config import Settings

if TYPE_CHECKING:
    # 型注釈のためだけに読む。実行時に scanners を import すると、scanners が refs を
    # import しているため循環する（notices は add を持つものとして使うだけ）
    from .scanners import Notices

# *.app を探すときに下る深さ（/Applications/Vendor/Tool.app や Utilities を拾うため）
_APP_SEARCH_DEPTH = 2


def _read_plist(path: Path) -> dict:
    try:
        with open(path, "rb") as fh:
            data = plistlib.load(fh)
    except Exception:  # 壊れた plist や権限不足は「読めなかった」として扱う
        return {}
    return data if isinstance(data, dict) else {}


def _note(notices: Notices | None, path: Path, error: OSError) -> None:
    """フォルダの一覧を取得できなかったことを notices に知らせる。

    アプリや launchd の置き場が読めないと、そこにある参照元を見落とし「参照元なし」と
    判定する方向に働く。利用者が気づけるよう記録する（存在しない場所は Notices.add が除く）。
    """
    if notices is not None:
        notices.add(path, error)


def _iter_apps(root: Path, depth: int, notices: Notices | None = None):
    try:
        entries = list(root.iterdir())
    except OSError as exc:
        _note(notices, root, exc)
        return
    for entry in entries:
        if entry.name.endswith(".app"):
            yield entry
        elif depth > 0 and entry.is_dir() and not entry.is_symlink():
            yield from _iter_apps(entry, depth - 1, notices)


def installed_bundle_ids(settings: Settings, notices: Notices | None = None) -> set[str]:
    ids: set[str] = set()
    for root in settings.app_dirs or []:
        for app in _iter_apps(root, _APP_SEARCH_DEPTH, notices):
            bundle_id = _read_plist(app / "Contents/Info.plist").get("CFBundleIdentifier")
            if isinstance(bundle_id, str) and bundle_id:
                ids.add(bundle_id.lower())
    return ids


def agent_program(plist: dict) -> str | None:
    """launchd の設定が起動するプログラムのパス。指定がなければ None。"""
    program = plist.get("Program")
    if isinstance(program, str) and program:
        return program
    arguments = plist.get("ProgramArguments")
    if isinstance(arguments, list) and arguments and isinstance(arguments[0], str):
        return arguments[0] or None
    return None


def is_broken_agent(plist_path: Path) -> bool:
    """起動先のプログラムが存在しない（＝機能しない）launchd の設定か。

    「存在しない」と言い切れる場合だけ True にする。次の場合は判定できないので False:
      - 権限がなく、起動先があるかどうかを確かめられない
      - plist が読めない、起動先の指定がない
      - 起動先が絶対パスでない（launchd が PATH から探すため、ここでは確かめられない）
      - 起動先が接続されていない外付けボリューム上にある（つなげば動く可能性がある）
    """
    program = agent_program(_read_plist(plist_path))
    if program is None or not program.startswith("/"):
        return False
    parts = Path(program).parts  # ('/', 'Volumes', '<名前>', ...)
    if len(parts) >= 3 and parts[1] == "Volumes" and not os.path.exists(os.path.join(*parts[:3])):
        return False
    try:
        os.stat(program)
    except (FileNotFoundError, NotADirectoryError):
        return True
    except (OSError, ValueError):
        # 権限不足などで確かめられない場合や、パスとして扱えない値（NUL を含むなど）の場合は、
        # 「機能している」側に倒して残す
        return False
    return False


def launchd_labels(settings: Settings, notices: Notices | None = None) -> set[str]:
    labels: set[str] = set()
    user_agents = settings.library / "LaunchAgents"
    for root in settings.launchd_dirs or []:
        # Path.glob は一覧を取得できなくても例外を出さず空を返すため、失敗を知らせられない。
        # そこで開く・列挙する・閉じるを 1 回の os.scandir で行い、途中の失敗も拾う
        # （存在しない場所は Notices.add が除外する）。抽出条件は以前の root.glob("*.plist") の
        # 実際の動作に合わせる: 名前が ".plist" で終わるもの（大文字小文字を区別する）。
        # ドットで始まる名前・フォルダ・リンク切れのシンボリックリンクも glob と同じく含める。
        # 結果は集合 labels に入れるだけなので、列挙の順序には依存しない
        try:
            with os.scandir(root) as it:
                entries = [root / entry.name for entry in it if entry.name.endswith(".plist")]
        except OSError as exc:
            _note(notices, root, exc)
            continue
        for plist in entries:
            # 利用者の LaunchAgents にある機能しない設定は、参照元として数えない
            # （数えると、その設定の残骸がいつまでも残る）。システム側の設定は、
            # 起動先を利用者の権限で確かめられないことがあるため、従来どおりすべて数える
            if root == user_agents and is_broken_agent(plist):
                continue
            # Label が読めない場合に備え、ファイル名（拡張子なし）も参照元として数える
            labels.add(plist.stem.lower())
            label = _read_plist(plist).get("Label")
            if isinstance(label, str) and label:
                labels.add(label.lower())
    return labels


def _vendor(identifier: str) -> str:
    """逆ドメイン名の先頭 2 要素（com.example.app → com.example）。"""
    return ".".join(identifier.split(".")[:2])


def is_referenced(identifier: str, known: set[str]) -> bool:
    """identifier が既知の ID から参照されているとみなせるか（迷ったら残す側に倒す）。

    次のどれかに当たれば参照ありとする:
      - 既知の ID と一致する
      - どちらかがもう一方の接頭辞（ヘルパーや拡張は「親の ID + .helper」になる）
      - 同じベンダー（先頭 2 要素が同じ）の ID が 1 つでも残っている。
        入力メソッドのように、設定名がアプリのバンドル ID と揃わない製品を守るため
    """
    ident = identifier.lower()
    if ident in known:
        return True
    vendor = _vendor(ident)
    for other in known:
        if ident.startswith(other + ".") or other.startswith(ident + "."):
            return True
        if "." in vendor and _vendor(other) == vendor:
            return True
    return False


def spotlight_has_app(bundle_id: str) -> bool:
    """Spotlight に該当バンドル ID のアプリがあるか。判定できないときは True（残す）。"""
    # バンドル ID に引用符などが含まれる場合は問い合わせを組み立てず、参照ありとして残す
    if not bundle_id or any(ch in bundle_id for ch in "'\"\\*"):
        return True
    try:
        result = subprocess.run(
            ["/usr/bin/mdfind", f"kMDItemCFBundleIdentifier == '{bundle_id}'c"],
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return True
    if result.returncode != 0:
        return True
    return bool(result.stdout.strip())
