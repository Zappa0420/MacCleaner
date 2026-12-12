"""カテゴリ別の不要ファイル検出。ここでは検出だけを行い、ファイルには一切触れない。"""

from __future__ import annotations

import errno
import os
import re
import stat
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from . import refs
from .config import (CATEGORIES, LEFTOVER_DIRS, ExcludeMatcher, Settings, is_inside_mac_skipped, is_mac_file_content,
                     is_mac_file_name, is_mac_skipped_name)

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
# 逆ドメイン形式（com.example.app のように 3 要素以上）の名前だけをバンドル ID として扱う。
# 照合は fullmatch で行う（match と末尾の「$」では、末尾に改行が付いた名前にも一致するため）
_BUNDLE_ID_RE = re.compile(r"[A-Za-z0-9-]+(\.[A-Za-z0-9_-]+){2,}")

# 読めなかった場所として保持する最大件数。外付けディスクなどで大量に出ても、出力とログが膨らまないようにする
MAX_NOTICES = 200


class Notices:
    """スキャン中に中身の一覧を取得できなかったフォルダ（読めなかった場所）を集める。

    これまでは黙って飛ばしていたため、アクセス許可のない外付けディスクなどを指定すると
    理由が分からないまま 0 件になっていた。存在しない場所は異常ではないので数えない。
    同じ場所は 1 回だけ数え、保持するのは MAX_NOTICES 件まで（total は上限を超えても数える）。
    watch に場所を渡すと、その場所そのもの・配下の失敗の件数を watched_total に数える。
    """

    def __init__(self, limit: int = MAX_NOTICES, watch=None) -> None:
        self.limit = limit
        self.items: list[dict] = []
        self.total = 0
        self._seen: set[str] = set()
        # 見張る場所（利用者が指定した探す場所など）。その場所そのもの・配下の失敗を
        # watched_total に数える。保持する items は上限で打ち切られるため、上限の後に
        # 初めて現れた失敗も呼び出し側（GUI など）が見落とさないよう、件数は別に数える。
        # 末尾の区切りに左右されないよう、区切りを取り除いた形で持つ（ルート "/" は "" になり、
        # 下の _watched では「すべての絶対パスが配下」として扱われる）
        self._watch = [str(root).rstrip(os.sep) for root in (watch or [])]
        self.watched_total = 0

    def add(self, path, error: OSError) -> None:
        if isinstance(error, (FileNotFoundError, NotADirectoryError)):
            return
        key = str(path)
        # _seen には保持しなかった分も含めてすべての場所を入れるので、上限を超えた後の
        # 重複も 1 回だけ数える（total も watched_total も、同じ場所を 2 回数えることはない）
        if key in self._seen:
            return
        self._seen.add(key)
        self.total += 1
        if self._watched(key):
            self.watched_total += 1
        if len(self.items) < self.limit:
            self.items.append({"path": key, "message": _error_message(error)})

    def _watched(self, key: str) -> bool:
        """key が見張る場所のどれか、そのもの又は配下か。

        単純な前方一致だと /Volumes/USB が /Volumes/USB2/... に一致してしまうので、
        「同じ」か「見張る場所 + 区切り」で始まるかで判定する。
        """
        key = key.rstrip(os.sep)
        return any(key == root or key.startswith(root + os.sep) for root in self._watch)

    @property
    def overflow(self) -> int:
        """上限を超えて保持しなかった件数。"""
        return self.total - len(self.items)


def _error_message(error: OSError) -> str:
    """読めなかった理由を利用者向けの日本語にする。"""
    code = getattr(error, "errno", None)
    if isinstance(error, PermissionError) or code in (errno.EPERM, errno.EACCES):
        return "アクセスが許可されていません"
    if code:
        return os.strerror(code)
    return str(error)


def _note(notices: Notices | None, path, error: OSError) -> None:
    """notices が指定されていれば記録する（os.walk の onerror からも使う）。"""
    if notices is not None:
        notices.add(path, error)


def _walk_onerror(notices: Notices | None) -> Callable[[OSError], None]:
    """os.walk がフォルダの一覧を取得できなかったときに呼ぶ関数。失敗したフォルダは error.filename にある。"""
    def onerror(error: OSError) -> None:
        _note(notices, error.filename if error.filename is not None else "", error)
    return onerror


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


def tree_stats(path: Path, notices: Notices | None = None) -> tuple[int, float] | None:
    """path 配下の合計サイズと最新の更新時刻を返す。

    シンボリックリンクはたどらない。読めない項目や、ソケット・FIFO など
    通常ファイル以外が含まれる場合は「使用中かもしれない」ので None を返し、
    呼び出し側で対象外にする。消せない印が付いた項目を含む場合も同じ。
    フォルダの中身の一覧を取得できなかった場合は、notices にその場所を記録する。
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
    except OSError as exc:
        _note(notices, path, exc)
        return None
    unusable = False
    for child in children:
        sub = tree_stats(child, notices)
        if sub is None:
            if notices is None:
                return None  # 記録先がなければ、結果（候補にしない）が決まった時点で抜ける
            # 候補から外すことはここで決まるが、後ろに読めないフォルダがあると
            # 列挙の順序しだいで「読めなかった場所」に出なくなる。notices がある場合は
            # 残りも同じ規則（この関数の再帰）で最後まで調べ、記録を漏らさない
            unusable = True
            continue
        total += sub[0]
        newest = max(newest, sub[1])
    return None if unusable else (total, newest)


def _children(directory: Path, notices: Notices | None = None) -> list[Path]:
    try:
        with os.scandir(directory) as it:
            return sorted(Path(entry.path) for entry in it)
    except OSError as exc:
        _note(notices, directory, exc)
        return []


def _age_days(settings: Settings, mtime: float) -> int:
    return int((settings.now - mtime) // _DAY)


def scan_logs(settings: Settings, notices: Notices | None = None) -> list[Item]:
    """~/Library/Logs 配下で、log_days 日より古い通常ファイル。ディレクトリ自体は残す。"""
    root = settings.library / "Logs"
    cutoff = settings.now - settings.log_days * _DAY
    items: list[Item] = []
    for dirpath, dirnames, filenames in os.walk(root, onerror=_walk_onerror(notices), followlinks=False):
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
                    own_only: bool, notices: Notices | None = None) -> list[Item]:
    """root 直下の項目のうち、配下すべてが days 日より古いものを項目単位で検出する。"""
    cutoff = settings.now - days * _DAY
    uid = os.getuid()
    items: list[Item] = []
    for path in _children(root, notices):
        if _is_protected(path.name) or path.is_symlink():
            continue
        if own_only:
            try:
                if os.lstat(path).st_uid != uid:
                    continue
            except OSError:
                continue
        stats = tree_stats(path, notices)
        if stats is None or stats[1] >= cutoff:
            continue
        items.append(
            _make_item(settings, category, path, stats[0], stats[1],
                       f"{_age_days(settings, stats[1])} 日間更新なし")
        )
    return items


def scan_temp(settings: Settings, notices: Notices | None = None) -> list[Item]:
    """利用者ごとの一時ディレクトリ直下で、tmp_days 日より古い自分の所有物。"""
    if settings.tmp_dir is None:
        return []
    return _scan_top_level(settings, "temp", Path(settings.tmp_dir), settings.tmp_days, True,
                           notices)


def scan_caches(settings: Settings, notices: Notices | None = None) -> list[Item]:
    """~/Library/Caches 直下で、cache_days 日より古いキャッシュ。"""
    return _scan_top_level(settings, "caches", settings.library / "Caches",
                           settings.cache_days, False, notices)


# ByHost の設定名の末尾に付く、この Mac を表す識別子（UUID、または 12 桁の 16 進数）。
# 末尾は「\Z」で示す（「$」は末尾の改行の手前にも一致するため）
_HOST_SUFFIX_RE = re.compile(
    r"\.([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}|[0-9A-Fa-f]{12})\Z")


def _orphan_candidates(settings: Settings, notices: Notices | None = None) -> list[tuple[Path, str]]:
    """(パス, バンドル ID) の候補。設定ファイル（ホスト別を含む）と保存されたウインドウ状態。"""
    out: list[tuple[Path, str]] = []
    prefs = settings.library / "Preferences"
    for path in _children(prefs, notices):
        if path.suffix == ".plist" and not path.is_symlink() and path.is_file():
            out.append((path, path.stem))
    for path in _children(prefs / "ByHost", notices):
        if path.suffix == ".plist" and not path.is_symlink() and path.is_file():
            # 「<バンドル ID>.<この Mac の識別子>.plist」から識別子を除く
            out.append((path, _HOST_SUFFIX_RE.sub("", path.stem)))
    for path in _children(settings.library / "Saved Application State", notices):
        if path.name.endswith(".savedState") and not path.is_symlink() and path.is_dir():
            out.append((path, path.name[: -len(".savedState")]))
    return out


def _leftover_candidates(settings: Settings, notices: Notices | None = None) -> list[tuple[Path, str]]:
    """(パス, バンドル ID) の候補。アプリごとのデータ置き場の直下にある項目。"""
    out: list[tuple[Path, str]] = []
    for name in LEFTOVER_DIRS:
        for path in _children(settings.library / name, notices):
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
                       spotlight: Callable[[str], bool] | None,
                       notices: Notices | None = None) -> list[Item]:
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
    # アプリや launchd の置き場が読めないと「参照元なし」と判定する方向に働くので、notices に知らせる
    known = refs.installed_bundle_ids(settings, notices) | refs.launchd_labels(settings, notices)
    cutoff = settings.now - settings.orphan_days * _DAY
    items: list[Item] = []
    for path, bundle_id in candidates:
        if _is_protected(bundle_id) or not _BUNDLE_ID_RE.fullmatch(bundle_id):
            continue
        if refs.is_referenced(bundle_id, known):
            continue
        stats = tree_stats(path, notices)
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
                 spotlight: Callable[[str], bool] | None = None,
                 notices: Notices | None = None) -> list[Item]:
    """どのアプリからも参照されない設定ファイル（ホスト別の設定、ウインドウ状態を含む）。"""
    return _scan_unreferenced(settings, "orphans", _orphan_candidates(settings, notices), spotlight,
                              notices)


def scan_leftovers(settings: Settings,
                   spotlight: Callable[[str], bool] | None = None,
                   notices: Notices | None = None) -> list[Item]:
    """アンインストール済みとみられるアプリが残したデータ。"""
    return _scan_unreferenced(settings, "leftovers", _leftover_candidates(settings, notices), spotlight,
                              notices)


def scan_launchagents(settings: Settings, notices: Notices | None = None) -> list[Item]:
    """~/Library/LaunchAgents のうち、起動先のプログラムが存在しない設定。"""
    items: list[Item] = []
    for path in _children(settings.library / "LaunchAgents", notices):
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


def _read_head(path: Path) -> bytes:
    """ファイルの先頭 4 バイト。読めなければ空。"""
    try:
        with open(path, "rb") as handle:
            return handle.read(4)
    except OSError:
        return b""


def is_excluded(path: Path, settings: Settings) -> bool:
    """path が、利用者が除外に指定した場所に触れるか（Settings.is_excluded を参照）。"""
    return settings.is_excluded(path)


def scan_macfiles(settings: Settings, notices: Notices | None = None) -> list[Item]:
    """利用者が指定した場所から、Mac が自動で作る付随ファイルを探す。

    対象は .DS_Store と、._ で始まる AppleDouble 形式のファイルだけ。自分の所有物に限り、
    リンクはたどらず、指定した場所と別のディスクには入らない。
    指定した場所そのものや、途中のフォルダの中身を読めなかった場合は notices に記録する。
    """
    uid = os.getuid()
    excluded = ExcludeMatcher(settings.excludes)
    found: dict[Path, Item] = {}
    for target in settings.mac_targets:
        target = Path(target)
        try:
            root_stat = os.stat(target)
        except OSError as exc:
            _note(notices, target, exc)
            continue
        if not stat.S_ISDIR(root_stat.st_mode):
            continue
        # 指定された場所そのものが、中へ入らないと決めたフォルダ（.git やアプリの中など）なら探さない
        if is_inside_mac_skipped(target):
            continue
        # 指定した場所そのものの一覧が取れない場合も、途中のフォルダと同じく onerror で記録される
        for dirpath, dirnames, filenames in os.walk(target, onerror=_walk_onerror(notices),
                                                    followlinks=False):
            directory = Path(dirpath)
            keep = []
            for name in dirnames:
                child = directory / name
                if is_mac_skipped_name(name):
                    continue
                try:
                    child_stat = os.lstat(child)
                except OSError:
                    continue
                # 別のディスク（マウントされた場所）には入らない。消せない印の付いたフォルダも見ない
                if child_stat.st_dev != root_stat.st_dev or is_undeletable(child_stat):
                    continue
                # 除外した場所そのものと配下には入らない。除外した場所を中に含むだけのフォルダには入る
                if excluded.matches(child, containers=False):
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
                elif is_mac_file_content(name, _read_head(path)):
                    reason = "付加情報の控え（AppleDouble）"
                else:
                    continue  # 名前が ._ で始まるだけの別のファイル
                found[path] = _make_item(settings, "macfiles", path, _disk_size(st), st.st_mtime, reason)
    return sorted(found.values(), key=lambda i: str(i.path))


# どのスキャナーも (settings, notices=...) で呼べる
_SCANNERS: dict[str, Callable[..., list[Item]]] = {
    "logs": scan_logs,
    "temp": scan_temp,
    "caches": scan_caches,
    "orphans": scan_orphans,
    "launchagents": scan_launchagents,
    "leftovers": scan_leftovers,
    "macfiles": scan_macfiles,
}


def scan(settings: Settings, categories: tuple[str, ...] = CATEGORIES,
         notices: Notices | None = None) -> list[Item]:
    """検出する。notices を渡すと、中身を読めなかったフォルダをそこへ集める。"""
    items: list[Item] = []
    for category in categories:
        items.extend(_SCANNERS[category](settings, notices=notices))
    # 項目そのものか、それを入れているフォルダに消せない印があれば外す
    # （フォルダに「変更できない」印があると、中の項目は取り除けない）
    excluded = ExcludeMatcher(settings.excludes)
    return [item for item in items
            if not _has_undeletable_flag(item.path) and not _has_undeletable_flag(item.path.parent)
            and not excluded.matches(item.path)]


def _has_undeletable_flag(path: Path) -> bool:
    """path そのものに消せない印が付いているか。"""
    try:
        return is_undeletable(os.lstat(path))
    except OSError:
        return False
