"""スキャン対象の場所と保持期間の設定。

テストでは home / tmp_dir などを一時ディレクトリへ差し替えて使う。
"""

from __future__ import annotations

import os
import time
from dataclasses import dataclass, field
from pathlib import Path

# os.confstr の名前が Python に登録されていないため番号で引く（_CS_DARWIN_USER_TEMP_DIR）
_CS_DARWIN_USER_TEMP_DIR = 65537

CATEGORIES = ("logs", "temp", "caches", "orphans", "launchagents", "leftovers", "macfiles")

CATEGORY_LABELS = {
    "logs": "ログファイル",
    "temp": "一時ファイル",
    "caches": "キャッシュ",
    "orphans": "参照されない設定ファイル",
    "launchagents": "機能しない自動起動の設定",
    "leftovers": "アプリの残りデータ",
    "macfiles": "Mac 特有のファイル",
}


def is_mac_file_name(name: str) -> bool:
    """Mac が自動で作る付随ファイルの名前か（.DS_Store と、._ で始まる AppleDouble ファイル）。"""
    return name == ".DS_Store" or (name.startswith("._") and len(name) > 2)


# AppleDouble 形式（._ で始まるファイル）の先頭 4 バイト
APPLEDOUBLE_MAGIC = b"\x00\x05\x16\x07"


def is_mac_file_content(name: str, head: bytes) -> bool:
    """名前と先頭のバイト列から、Mac 特有のファイルと認めてよいか。

    .DS_Store は名前だけで認める。._ で始まるものは、名前が似ているだけの別のファイルを
    巻き込まないよう、AppleDouble 形式であることを先頭のバイト列で確かめる。
    検出と削除の両方でこの判定を使う。
    """
    if name == ".DS_Store":
        return True
    return is_mac_file_name(name) and head[:4] == APPLEDOUBLE_MAGIC


# Mac 特有のファイルを探すときに中へ入らないフォルダ。
# システムが管理する場所と、中身を勝手に変えると壊れるまとまり（アプリやライブラリなど）
MAC_SKIP_NAMES = frozenset({".git", ".hg", ".svn", ".Trashes", ".Trash", ".Spotlight-V100", ".fseventsd",
                            ".DocumentRevisions-V100", ".TemporaryItems", ".MobileBackups"})
MAC_SKIP_SUFFIXES = (".app", ".framework", ".bundle", ".plugin", ".kext", ".appex", ".xpc",
                     ".photoslibrary", ".musiclibrary", ".tvlibrary", ".sparsebundle")


def is_mac_skipped_name(name: str) -> bool:
    return name in MAC_SKIP_NAMES or name.endswith(MAC_SKIP_SUFFIXES)


def is_inside_mac_skipped(path: Path) -> bool:
    """path そのものか上位のどれかが、中へ入らないと決めたフォルダか（書かれたパスと実体の両方で調べる）。"""
    for form in {Path(path), Path(os.path.realpath(path))}:
        if any(is_mac_skipped_name(part) for part in form.parts):
            return True
    return False


# 実行ログ（~/.local/share/maccleaner/logs）を残す日数。ファイル名の日時で判定し、これより古いものは
# 次の実行時に自動で消す。スキャンのログは見つけた項目をすべて書くため 1 回で数 MB になり得るので短く、
# 削除（clean）のログは「何をどこから消したか」の唯一の記録なので長く残す
SCAN_LOG_KEEP_DAYS = 30
CLEAN_LOG_KEEP_DAYS = 365

# アンインストール済みアプリのデータが残りやすい ~/Library 配下の場所。
# Containers / Group Containers はシステムが保護していて移動できない場合があるため含めない
LEFTOVER_DIRS = ("Application Support", "HTTPStorages", "WebKit", "Cookies")


def _user_temp_dir() -> Path | None:
    """利用者ごとの一時ディレクトリ（/var/folders/.../T）。取得できなければ None。"""
    try:
        value = os.confstr(_CS_DARWIN_USER_TEMP_DIR)
    except (ValueError, OSError):
        return None
    return Path(value) if value else None


def _identity(path: Path, follow: bool) -> tuple[int, int] | None:
    """path の実体を見分ける値（デバイス番号と inode 番号）。存在しなければ None。"""
    try:
        info = os.stat(path) if follow else os.lstat(path)
    except (OSError, ValueError):
        return None
    return info.st_dev, info.st_ino


class ExcludeMatcher:
    """あるパスが、除外に指定された場所に触れるかを調べる。

    パスの文字列に加えて、実体（デバイス番号と inode 番号）でも比べる。大文字と小文字を区別しない
    ディスクでは、同じ場所を別の綴りで書けて、文字列の比較だけではすり抜けるため。
    何件もまとめて調べるときは 1 つ作って使い回す（フォルダの実体を覚えておき、調べ直さない）。
    """

    def __init__(self, excludes: list[Path]) -> None:
        self._bases: set[Path] = set()
        self._ids: set[tuple[int, int]] = set()           # 除外した場所の実体
        self._ancestor_ids: set[tuple[int, int]] = set()  # 除外した場所の上位フォルダの実体
        self._memo: dict[Path, tuple[int, int] | None] = {}
        for exclude in excludes:
            exclude = Path(exclude)
            self._bases.update({exclude, Path(os.path.realpath(exclude))})
            identity = _identity(exclude, follow=True)
            if identity is None:
                continue
            self._ids.add(identity)
            for parent in Path(os.path.realpath(exclude)).parents:
                parent_id = self._folder_id(parent)
                if parent_id is not None:
                    self._ancestor_ids.add(parent_id)

    def _folder_id(self, folder: Path) -> tuple[int, int] | None:
        if folder not in self._memo:
            self._memo[folder] = _identity(folder, follow=True)
        return self._memo[folder]

    def matches(self, path: Path, containers: bool = True) -> bool:
        """path が除外した場所そのものか、その配下なら True。

        containers が True なら、除外した場所を中に含むフォルダも True にする。削除の候補を決める
        ときはこちらを使う（そのフォルダを消すと、除外した場所も消えるため）。
        フォルダの中を探し進めるかどうかを決めるときは False にする（除外した場所を含むフォルダでも、
        除外していない部分は探す必要があるため）。
        """
        if not self._bases:
            return False
        # 1. 文字列で比べる（存在しない場所の指定にも効く）
        for form in {path, Path(os.path.realpath(path.parent)) / path.name}:
            for base in self._bases:
                if form == base or base in form.parents or (containers and form in base.parents):
                    return True
        # 2. 実体で比べる。path 自身はリンクをたどらず、上位のフォルダはたどって調べる
        own = _identity(path, follow=False)
        if own is not None and (own in self._ids or (containers and own in self._ancestor_ids)):
            return True
        return any(self._folder_id(parent) in self._ids for parent in path.parents)


@dataclass
class Settings:
    home: Path = field(default_factory=Path.home)
    tmp_dir: Path | None = field(default_factory=_user_temp_dir)
    # アプリ（*.app）を探す場所。None なら home から既定値を組み立てる
    app_dirs: list[Path] | None = None
    # launchd の plist を探す場所。None なら既定値
    launchd_dirs: list[Path] | None = None
    log_days: int = 7
    tmp_days: int = 3
    cache_days: int = 30
    orphan_days: int = 30
    # Spotlight（mdfind）でバンドル ID を持つアプリを追加確認するか
    use_spotlight: bool = True
    # Mac 特有のファイル（.DS_Store など）を探す場所。利用者が指定したフォルダやディスク。空なら探さない
    mac_targets: list[Path] = field(default_factory=list)
    # 検出から外す場所。これらと、その配下にある項目は一覧に出さない
    excludes: list[Path] = field(default_factory=list)
    now: float = field(default_factory=time.time)

    def __post_init__(self) -> None:
        self.home = Path(self.home)
        if self.app_dirs is None:
            self.app_dirs = [
                Path("/Applications"),
                Path("/System/Applications"),
                Path("/System/Library/CoreServices"),
                self.home / "Applications",
                # 入力メソッドは /Applications の外に置かれる
                Path("/Library/Input Methods"),
                self.home / "Library/Input Methods",
            ]
        if self.launchd_dirs is None:
            self.launchd_dirs = [
                self.home / "Library/LaunchAgents",
                Path("/Library/LaunchAgents"),
                Path("/Library/LaunchDaemons"),
            ]

    @property
    def library(self) -> Path:
        return self.home / "Library"

    @property
    def trash_dir(self) -> Path:
        return self.home / ".Trash"

    @property
    def log_dir(self) -> Path:
        return self.home / ".local/share/maccleaner/logs"

    def is_excluded(self, path: Path) -> bool:
        """path が、利用者が除外に指定した場所に触れるか。

        除外した場所そのもの・その配下に加えて、除外した場所を中に含むフォルダも該当とする
        （そのフォルダを消すと、除外した場所も一緒に消えるため）。
        書かれたとおりのパスと、リンクを解決したパスの両方で比べる。
        """
        return ExcludeMatcher(self.excludes).matches(Path(path))

    def allowed_roots(self) -> list[Path]:
        """削除対象として認める場所。これらの配下にないパスは決して移動しない。"""
        roots = [
            self.library / "Logs",
            self.library / "Caches",
            self.library / "Preferences",
            self.library / "Saved Application State",
            self.library / "LaunchAgents",
            *(self.library / name for name in LEFTOVER_DIRS),
        ]
        if self.tmp_dir is not None:
            roots.append(Path(self.tmp_dir))
        return roots
