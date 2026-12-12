"""カテゴリ別の不要ファイル検出。ここでは検出だけを行い、ファイルには一切触れない。"""

from __future__ import annotations

import os
import re
import stat
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from . import refs
from .config import is_mac_file_name, CATEGORIES, LEFTOVER_DIRS, Settings

_DAY = 86400

# Apple 純正のものは、参照元を外から確かめにくいので常に対象外にする
_PROTECTED_PREFIXES = ("com.apple.", "apple.", "group.com.apple.", "systemgroup.com.apple.",
                       "org.cups.")
# キャッシュ・一時ディレクトリ直下で、名前が Apple 接頭辞でなくてもシステムが使うもの
_PROTECTED_NAMES = {
    "TemporaryItems",
    "CloudKit",
    "Metadata",
    "GeoServices",
    "PassKit",
    "FamilyCircle",
    "familycircled",
    "askpermissiond",
}
# 逆ドメイン形式（com.example.app のように 3 要素以上）の名前だけをバンドル ID として扱う
_BUNDLE_ID_RE = re.compile(r"^[A-Za-z0-9-]+(\.[A-Za-z0-9_-]+){2,}$")


@dataclass
class Item:
    category: str
    path: Path
    size: int  # ディスク上の使用量（バイト）
    mtime: float  # 配下で最も新しい更新時刻
    reason: str
    risk: str = "unknown"  # RISK_* のいずれか
    risk_note: str = ""  # その区分にした理由（利用者向け）


# 削除したときの影響の区分
RISK_SAFE = "safe"  # 消しても問題ない（必要なら自動で作り直される）
RISK_UNKNOWN = "unknown"  # 判断できない
RISK_CAUTION = "caution"  # 悪影響が想定される

RISK_LABELS = {RISK_SAFE: "問題なし", RISK_UNKNOWN: "判断できない", RISK_CAUTION: "悪影響の可能性"}

def assess(category: str, path: Path, age_days: int) -> tuple[str, str]:
    """項目を削除したときの影響を区分する。迷う場合は「判断できない」にする。"""
    if category == "logs":
        return RISK_SAFE, "過去の記録です。消しても動作には影響しません"
    if category == "caches":
        return RISK_SAFE, "必要になればアプリが作り直します（次回の起動や表示が少し遅くなることがあります）"
    if category == "temp":
        # 分かるのは最後の更新時刻だけで、起動したままのアプリが読み続けている可能性は消せない
        return (RISK_UNKNOWN,
                f"最終更新から {age_days} 日たった一時ファイルです。起動したままのアプリが使っている可能性があります")
    if category == "orphans":
        if path.name.endswith(".savedState"):
            return RISK_SAFE, "ウインドウの配置などの復元情報です。アプリが見つからないため使われません"
        if path.parent.name == "ByHost":
            return (RISK_CAUTION,
                    "この Mac 専用のアプリ設定です。参照元の判定は推定のため、そのアプリを使っている場合は設定が失われます")
        return (RISK_CAUTION,
                "アプリの設定です。参照元の判定は推定のため、そのアプリを使っている・入れ直す場合は設定が失われます")
    if category == "launchagents":
        return RISK_SAFE, "起動先のプログラムがなく、ログインのたびに起動に失敗している設定です"
    if category == "leftovers":
        return (RISK_UNKNOWN,
                "アプリが見つからないデータです。書類や履歴など作り直せない内容を含む場合があります")
    if category == "macfiles":
        if path.name == ".DS_Store":
            return (RISK_SAFE,
                    "Finder がフォルダの表示設定（アイコンの位置や並び順）を覚えておくファイルです。"
                    "消すと表示設定が既定に戻ります")
        return (RISK_CAUTION,
                "Mac 以外の形式のディスクで、タグ・アイコン・コメントなどの付加情報を保存するファイルです。"
                "消すと、対になるファイルのそれらの情報が失われます")
    return RISK_UNKNOWN, ""


def _make_item(settings: Settings, category: str, path: Path, size: int, mtime: float,
               reason: str) -> Item:
    risk, note = assess(category, path, _age_days(settings, mtime))
    return Item(category, path, size, mtime, reason, risk, note)


def _is_protected(name: str) -> bool:
    lowered = name.lower()
    return name in _PROTECTED_NAMES or lowered.startswith(_PROTECTED_PREFIXES)


def _disk_size(st: os.stat_result) -> int:
    return st.st_blocks * 512


# 「消せない」「変更できない」を表すファイルの印（chflags のフラグ）。
# macOS は、システムのサービスごとの一時フォルダなどに SF_NOUNLINK や SF_RESTRICTED を付けて守っている。
# これらは利用者の権限では消せない（Operation not permitted）ので、最初から検出しない。
_SF_RESTRICTED = 0x00080000  # システム整合性保護（SIP）の対象。stat モジュールに定数がない版がある
_UNDELETABLE_FLAGS = (stat.UF_IMMUTABLE | stat.SF_IMMUTABLE | stat.UF_NOUNLINK | stat.SF_NOUNLINK
                      | _SF_RESTRICTED)


def is_undeletable(st: os.stat_result) -> bool:
    """システムや利用者が「消せない」印を付けた項目か。"""
    return bool(getattr(st, "st_flags", 0) & _UNDELETABLE_FLAGS)


def tree_stats(path: Path) -> tuple[int, float] | None:
    """path 配下の合計サイズと最新の更新時刻を返す。

    シンボリックリンクはたどらない。読めない項目や、ソケット・FIFO など
    通常ファイル以外が含まれる場合は「使用中かもしれない」ので None を返し、
    呼び出し側で対象外にする。消せない印が付いた項目を含む場合も同じ。
    """
    try:
        st = os.lstat(path)
    except OSError:
        return None
    if is_undeletable(st):
        return None
    mode = st.st_mode
    if stat.S_ISLNK(mode) or stat.S_ISREG(mode):
        return _disk_size(st), st.st_mtime
    if not stat.S_ISDIR(mode):
        return None
    total, newest = _disk_size(st), st.st_mtime
    try:
        with os.scandir(path) as it:
            children = [Path(entry.path) for entry in it]
    except OSError:
        return None
    for child in children:
        sub = tree_stats(child)
        if sub is None:
            return None
        total += sub[0]
        newest = max(newest, sub[1])
    return total, newest


def _children(directory: Path) -> list[Path]:
    try:
        with os.scandir(directory) as it:
            return sorted(Path(entry.path) for entry in it)
    except OSError:
        return []


def _age_days(settings: Settings, mtime: float) -> int:
    return int((settings.now - mtime) // _DAY)


def scan_logs(settings: Settings) -> list[Item]:
    """~/Library/Logs 配下で、log_days 日より古い通常ファイル。ディレクトリ自体は残す。"""
    root = settings.library / "Logs"
    cutoff = settings.now - settings.log_days * _DAY
    items: list[Item] = []
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = [d for d in dirnames if not _is_protected(d)]
        if _has_undeletable_flag(Path(dirpath)):
            # 変更できない印の付いたフォルダからは中身を取り除けないので、配下ごと探さない
            dirnames[:] = []
            continue
        for name in filenames:
            path = Path(dirpath) / name
            try:
                st = os.lstat(path)
            except OSError:
                continue
            if not stat.S_ISREG(st.st_mode) or st.st_mtime >= cutoff:
                continue
            items.append(
                _make_item(settings, "logs", path, _disk_size(st), st.st_mtime,
                           f"{_age_days(settings, st.st_mtime)} 日間更新なし")
            )
    return sorted(items, key=lambda i: str(i.path))


def _scan_top_level(settings: Settings, category: str, root: Path, days: int,
                    own_only: bool) -> list[Item]:
    """root 直下の項目のうち、配下すべてが days 日より古いものを項目単位で検出する。"""
    cutoff = settings.now - days * _DAY
    uid = os.getuid()
    items: list[Item] = []
    for path in _children(root):
        if _is_protected(path.name) or path.is_symlink():
            continue
        if own_only:
            try:
                if os.lstat(path).st_uid != uid:
                    continue
            except OSError:
                continue
        stats = tree_stats(path)
        if stats is None or stats[1] >= cutoff:
            continue
        items.append(
            _make_item(settings, category, path, stats[0], stats[1],
                       f"{_age_days(settings, stats[1])} 日間更新なし")
        )
    return items


def scan_temp(settings: Settings) -> list[Item]:
    """利用者ごとの一時ディレクトリ直下で、tmp_days 日より古い自分の所有物。"""
    if settings.tmp_dir is None:
        return []
    return _scan_top_level(settings, "temp", Path(settings.tmp_dir), settings.tmp_days, True)


def scan_caches(settings: Settings) -> list[Item]:
    """~/Library/Caches 直下で、cache_days 日より古いキャッシュ。"""
    return _scan_top_level(settings, "caches", settings.library / "Caches",
                           settings.cache_days, False)


# ByHost の設定名の末尾に付く、この Mac を表す識別子（UUID、または 12 桁の 16 進数）
_HOST_SUFFIX_RE = re.compile(
    r"\.([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}|[0-9A-Fa-f]{12})$")


def _orphan_candidates(settings: Settings) -> list[tuple[Path, str]]:
    """(パス, バンドル ID) の候補。設定ファイル（ホスト別を含む）と保存されたウインドウ状態。"""
    out: list[tuple[Path, str]] = []
    prefs = settings.library / "Preferences"
    for path in _children(prefs):
        if path.suffix == ".plist" and not path.is_symlink() and path.is_file():
            out.append((path, path.stem))
    for path in _children(prefs / "ByHost"):
        if path.suffix == ".plist" and not path.is_symlink() and path.is_file():
            # 「<バンドル ID>.<この Mac の識別子>.plist」から識別子を除く
            out.append((path, _HOST_SUFFIX_RE.sub("", path.stem)))
    for path in _children(settings.library / "Saved Application State"):
        if path.name.endswith(".savedState") and not path.is_symlink() and path.is_dir():
            out.append((path, path.name[: -len(".savedState")]))
    return out


def _leftover_candidates(settings: Settings) -> list[tuple[Path, str]]:
    """(パス, バンドル ID) の候補。アプリごとのデータ置き場の直下にある項目。"""
    out: list[tuple[Path, str]] = []
    for name in LEFTOVER_DIRS:
        for path in _children(settings.library / name):
            if path.is_symlink():
                continue
            bundle_id = path.name
            if name == "Cookies":
                if not bundle_id.endswith(".binarycookies"):
                    continue
                bundle_id = bundle_id[: -len(".binarycookies")]
            out.append((path, bundle_id))
    return out


def _scan_unreferenced(settings: Settings, category: str, candidates: list[tuple[Path, str]],
                       spotlight: Callable[[str], bool] | None) -> list[Item]:
    """候補のうち、インストール済みアプリからも launchd からも参照されないもの。

    誤検出を避けるため、次のすべてを満たすものだけを対象にする:
      - 名前が逆ドメイン形式で、Apple 純正ではない
        （「Google」のような共有フォルダは、どのアプリのものか決められないので対象外）
      - 既知のバンドル ID・launchd Label と（接頭辞を含め）一致しない
      - orphan_days 日以上更新されていない（.app を持たないコマンドラインツールのデータを守る）
      - Spotlight にも該当するアプリがない
    """
    if spotlight is None:
        spotlight = refs.spotlight_has_app if settings.use_spotlight else (lambda _id: False)
    known = refs.installed_bundle_ids(settings) | refs.launchd_labels(settings)
    cutoff = settings.now - settings.orphan_days * _DAY
    items: list[Item] = []
    for path, bundle_id in candidates:
        if _is_protected(bundle_id) or not _BUNDLE_ID_RE.match(bundle_id):
            continue
        if refs.is_referenced(bundle_id, known):
            continue
        stats = tree_stats(path)
        if stats is None or stats[1] >= cutoff:
            continue
        if spotlight(bundle_id):
            continue
        items.append(
            _make_item(settings, category, path, stats[0], stats[1],
                       f"参照元のアプリなし、{_age_days(settings, stats[1])} 日間更新なし")
        )
    return items


def scan_orphans(settings: Settings,
                 spotlight: Callable[[str], bool] | None = None) -> list[Item]:
    """どのアプリからも参照されない設定ファイル（ホスト別の設定、ウインドウ状態を含む）。"""
    return _scan_unreferenced(settings, "orphans", _orphan_candidates(settings), spotlight)


def scan_leftovers(settings: Settings,
                   spotlight: Callable[[str], bool] | None = None) -> list[Item]:
    """アンインストール済みとみられるアプリが残したデータ。"""
    return _scan_unreferenced(settings, "leftovers", _leftover_candidates(settings), spotlight)


def scan_launchagents(settings: Settings) -> list[Item]:
    """~/Library/LaunchAgents のうち、起動先のプログラムが存在しない設定。"""
    items: list[Item] = []
    for path in _children(settings.library / "LaunchAgents"):
        if path.suffix != ".plist" or path.is_symlink() or not path.is_file():
            continue
        if _is_protected(path.stem) or not refs.is_broken_agent(path):
            continue
        try:
            st = os.lstat(path)
        except OSError:
            continue
        items.append(_make_item(settings, "launchagents", path, _disk_size(st), st.st_mtime,
                                "起動先のプログラムが存在しない"))
    return items


# AppleDouble 形式（._ で始まるファイル）の先頭 4 バイト
_APPLEDOUBLE_MAGIC = b"\x00\x05\x16\x07"

# Mac 特有のファイルを探すときに中へ入らないフォルダ。
# システムが管理する場所と、中身を勝手に変えると壊れるまとまり（アプリやライブラリなど）
_MAC_SKIP_NAMES = {".git", ".hg", ".svn", ".Trashes", ".Trash", ".Spotlight-V100", ".fseventsd",
                   ".DocumentRevisions-V100", ".TemporaryItems", ".MobileBackups"}
_MAC_SKIP_SUFFIXES = (".app", ".framework", ".bundle", ".plugin", ".kext", ".appex", ".xpc",
                      ".photoslibrary", ".musiclibrary", ".tvlibrary", ".sparsebundle")


def _is_appledouble(path: Path) -> bool:
    """._ で始まるファイルが本当に AppleDouble 形式か、先頭のバイト列で確かめる。"""
    try:
        with open(path, "rb") as handle:
            return handle.read(4) == _APPLEDOUBLE_MAGIC
    except OSError:
        return False


def is_excluded(path: Path, settings: Settings) -> bool:
    """path が、利用者が除外に指定した場所そのものか、その配下か。

    書かれたとおりのパスと、リンクを解決したパスの両方で比べる。
    """
    if not settings.excludes:
        return False
    forms = {path, Path(os.path.realpath(path.parent)) / path.name}
    for exclude in settings.excludes:
        for base in {Path(exclude), Path(os.path.realpath(exclude))}:
            for form in forms:
                if form == base or base in form.parents:
                    return True
    return False


def scan_macfiles(settings: Settings) -> list[Item]:
    """利用者が指定した場所から、Mac が自動で作る付随ファイルを探す。

    対象は .DS_Store と、._ で始まる AppleDouble 形式のファイルだけ。自分の所有物に限り、
    リンクはたどらず、指定した場所と別のディスクには入らない。
    """
    uid = os.getuid()
    found: dict[Path, Item] = {}
    for target in settings.mac_targets:
        target = Path(target)
        try:
            root_stat = os.stat(target)
        except OSError:
            continue
        if not stat.S_ISDIR(root_stat.st_mode):
            continue
        for dirpath, dirnames, filenames in os.walk(target, followlinks=False):
            directory = Path(dirpath)
            keep = []
            for name in dirnames:
                child = directory / name
                if name in _MAC_SKIP_NAMES or name.endswith(_MAC_SKIP_SUFFIXES):
                    continue
                try:
                    child_stat = os.lstat(child)
                except OSError:
                    continue
                # 別のディスク（マウントされた場所）には入らない。消せない印の付いたフォルダも見ない
                if child_stat.st_dev != root_stat.st_dev or is_undeletable(child_stat):
                    continue
                if is_excluded(child, settings):
                    continue
                keep.append(name)
            dirnames[:] = keep
            for name in filenames:
                if not is_mac_file_name(name):
                    continue
                path = directory / name
                if path in found:
                    continue
                try:
                    st = os.lstat(path)
                except OSError:
                    continue
                if not stat.S_ISREG(st.st_mode) or st.st_uid != uid:
                    continue
                if name == ".DS_Store":
                    reason = "Finder の表示設定"
                elif _is_appledouble(path):
                    reason = "付加情報の控え（AppleDouble）"
                else:
                    continue  # 名前が ._ で始まるだけの別のファイル
                found[path] = _make_item(settings, "macfiles", path, _disk_size(st), st.st_mtime, reason)
    return sorted(found.values(), key=lambda i: str(i.path))


_SCANNERS: dict[str, Callable[[Settings], list[Item]]] = {
    "logs": scan_logs,
    "temp": scan_temp,
    "caches": scan_caches,
    "orphans": scan_orphans,
    "launchagents": scan_launchagents,
    "leftovers": scan_leftovers,
    "macfiles": scan_macfiles,
}


def scan(settings: Settings, categories: tuple[str, ...] = CATEGORIES) -> list[Item]:
    items: list[Item] = []
    for category in categories:
        items.extend(_SCANNERS[category](settings))
    # 項目そのものか、それを入れているフォルダに消せない印があれば外す
    # （フォルダに「変更できない」印があると、中の項目は取り除けない）
    return [item for item in items
            if not _has_undeletable_flag(item.path) and not _has_undeletable_flag(item.path.parent)
            and not is_excluded(item.path, settings)]


def _has_undeletable_flag(path: Path) -> bool:
    """path そのものに消せない印が付いているか。"""
    try:
        return is_undeletable(os.lstat(path))
    except OSError:
        return False
