"""実行ログ（JSON Lines）。何を検出し、何をゴミ箱へ移したかを残す。"""

from __future__ import annotations

import json
import os
import time
from pathlib import Path

from .config import Settings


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
