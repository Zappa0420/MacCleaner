"""実行ログ（JSON Lines）。何を検出し、何をゴミ箱へ移し、何が読めなかったかを残す。"""

from __future__ import annotations

import json
import os
import re
import stat
import time
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from .config import CLEAN_LOG_KEEP_DAYS, SCAN_LOG_KEEP_DAYS, Settings

# RunLog が作るログの名前（YYYYMMDD_HHMMSS_<scan|clean>_<pid>.jsonl）。
# 一覧と自動の整理は、この形の名前の通常ファイルだけを扱う（ほかのファイルには触れない）。
# 照合は必ず fullmatch で行う。match と末尾の「$」では、末尾に改行が付いた別の名前
# （...jsonl\n）にも一致し、関係のないファイルを自動で消してしまうため
_LOG_NAME_RE = re.compile(r"(\d{8}_\d{6})_(scan|clean)_\d+\.jsonl")

_KEEP_DAYS = {"scan": SCAN_LOG_KEEP_DAYS, "clean": CLEAN_LOG_KEEP_DAYS}


@dataclass
class LogFile:
    name: str
    path: Path
    command: str  # "scan" または "clean"
    time: datetime  # ファイル名の日時（ローカル時刻）
    size: int


def list_logs(log_dir: Path) -> list[LogFile]:
    """log_dir 直下の実行ログを新しい順に返す。

    名前が RunLog の形に合う通常ファイルだけを返す（lstat で確かめ、リンクは含めない）。
    フォルダがない・読めない場合は空。
    """
    logs: list[LogFile] = []
    try:
        with os.scandir(log_dir) as it:
            names = [entry.name for entry in it]
    except OSError:
        return []
    for name in names:
        match = _LOG_NAME_RE.fullmatch(name)
        if match is None:
            continue
        try:
            stamp = datetime.strptime(match.group(1), "%Y%m%d_%H%M%S")
        except ValueError:
            continue  # 13 月など、日時として成り立たない名前
        path = Path(log_dir) / name
        try:
            st = os.lstat(path)
        except OSError:
            continue
        if not stat.S_ISREG(st.st_mode):
            continue
        logs.append(LogFile(name, path, match.group(2), stamp, st.st_size))
    # 同じ秒のものは名前（pid）で並べ、順序を安定させる
    logs.sort(key=lambda log: (log.time, log.name), reverse=True)
    return logs


def prune_logs(log_dir: Path, keep: Path | None = None, now: float | None = None) -> None:
    """保持日数を過ぎた実行ログを消す。keep（今書いているログ）は消さない。失敗は無視する。

    スキャンのログは検出した項目をすべて書くため、1 回で数 MB になり得る。放っておくと
    際限なく増えるので、実行のたびに古いものを自動で消す。削除（clean）のログは、
    何をどこから消したかをあとで確かめるための記録なので、スキャンより長く残す。
    """
    now = time.time() if now is None else now
    for log in list_logs(log_dir):
        if keep is not None and log.name == Path(keep).name:
            continue
        # ファイル名の日時はローカル時刻なので、mktime でエポック秒へ直して比べる
        written = time.mktime(log.time.timetuple())
        if now - written <= _KEEP_DAYS[log.command] * 86400:
            continue
        try:
            # list_logs の確認の後に差し替えられても、unlink はリンク先をたどらない
            os.unlink(log.path)
        except OSError:
            pass


class RunLog:
    def __init__(self, settings: Settings, command: str) -> None:
        self.path: Path | None = None
        self._fh = None
        stamp = time.strftime("%Y%m%d_%H%M%S", time.localtime())
        try:
            settings.log_dir.mkdir(parents=True, exist_ok=True)
            path = settings.log_dir / f"{stamp}_{command}_{os.getpid()}.jsonl"
            self._fh = open(path, "a", encoding="utf-8")
            self.path = path
        except OSError:
            # ログが書けなくてもスキャン自体は続ける（clean 側は path が None なら中止する）
            self._fh = None
        if self.path is not None:
            try:
                prune_logs(settings.log_dir, keep=self.path)
            except Exception:
                # 古いログの整理に失敗しても、スキャンや削除は続ける
                pass

    def write(self, event: str, **fields) -> None:
        if self._fh is None:
            return
        record = {"time": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "event": event, **fields}
        self._fh.write(json.dumps(record, ensure_ascii=False) + "\n")
        self._fh.flush()

    def close(self) -> None:
        if self._fh is not None:
            self._fh.close()
            self._fh = None
