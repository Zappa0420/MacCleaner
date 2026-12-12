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
