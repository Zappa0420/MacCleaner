"""設定ファイルが「参照されているか」を判定するための識別子の収集。

参照元として扱うもの:
  - インストール済みアプリ（*.app）の CFBundleIdentifier
  - launchd の plist の Label
  - Spotlight が知っているアプリ（外付けボリュームなど既定の場所以外にあるもの）
"""

from __future__ import annotations

import plistlib
import subprocess
from pathlib import Path

from .config import Settings

# *.app を探すときに下る深さ（/Applications/Vendor/Tool.app や Utilities を拾うため）
_APP_SEARCH_DEPTH = 2


def _read_plist(path: Path) -> dict:
    try:
        with open(path, "rb") as fh:
            data = plistlib.load(fh)
    except Exception:  # 壊れた plist や権限不足は「読めなかった」として扱う
        return {}
    return data if isinstance(data, dict) else {}


def _iter_apps(root: Path, depth: int):
    try:
        entries = list(root.iterdir())
    except OSError:
        return
    for entry in entries:
        if entry.name.endswith(".app"):
            yield entry
        elif depth > 0 and entry.is_dir() and not entry.is_symlink():
            yield from _iter_apps(entry, depth - 1)


def installed_bundle_ids(settings: Settings) -> set[str]:
    ids: set[str] = set()
    for root in settings.app_dirs or []:
        for app in _iter_apps(root, _APP_SEARCH_DEPTH):
            bundle_id = _read_plist(app / "Contents/Info.plist").get("CFBundleIdentifier")
            if isinstance(bundle_id, str) and bundle_id:
                ids.add(bundle_id.lower())
    return ids


def launchd_labels(settings: Settings) -> set[str]:
    labels: set[str] = set()
    for root in settings.launchd_dirs or []:
        try:
            entries = list(root.glob("*.plist"))
        except OSError:
            continue
        for plist in entries:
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
