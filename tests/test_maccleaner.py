"""一時ディレクトリ上の擬似ホームを使ったテスト。実際のホームには触れない。"""

from __future__ import annotations

import io
import json
import os
import plistlib
import stat
import shutil
import tempfile
import time
import unittest
from datetime import datetime, timedelta
from unittest import mock
from pathlib import Path

from maccleaner import refs, scanners
from maccleaner import cli as cli_module
from maccleaner.cli import main
from maccleaner.config import Settings
from maccleaner.refs import is_referenced
from maccleaner.runlog import RunLog, list_logs
from maccleaner.trash import TrashError, delete_many, ensure_allowed, move_to_trash, resolve_anchors

DAY = 86400


def make_file(path: Path, age_days: float, content: bytes = b"x" * 100) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content)
    stamp = time.time() - age_days * DAY
    os.utime(path, (stamp, stamp))
    return path


def age_tree(path: Path, age_days: float) -> None:
    """ディレクトリ配下すべての更新時刻を古くする（作成時に親の時刻が新しくなるため）。"""
    stamp = time.time() - age_days * DAY
    for dirpath, _dirs, files in os.walk(path, topdown=False):
        for name in files:
            os.utime(Path(dirpath) / name, (stamp, stamp))
        os.utime(dirpath, (stamp, stamp))


class Base(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        # macOS の /var → /private/var のリンクを解決しておく
        self.root = Path(os.path.realpath(self._tmp.name))
        self.home = self.root / "home"
        self.lib = self.home / "Library"
        for sub in ("Logs", "Caches", "Preferences", "Saved Application State", "LaunchAgents"):
            (self.lib / sub).mkdir(parents=True)
        self.tmp = self.root / "T"
        self.tmp.mkdir()
        self.apps = self.root / "Applications"
        self.apps.mkdir()
        self.settings = Settings(
            home=self.home,
            tmp_dir=self.tmp,
            app_dirs=[self.apps],
            launchd_dirs=[self.lib / "LaunchAgents"],
            use_spotlight=False,
        )

    def add_app(self, name: str, bundle_id: str, parent: Path | None = None) -> None:
        info = (parent or self.apps) / f"{name}.app" / "Contents/Info.plist"
        info.parent.mkdir(parents=True)
        with open(info, "wb") as fh:
            plistlib.dump({"CFBundleIdentifier": bundle_id}, fh)

    def paths(self, items) -> set[str]:
        return {str(i.path.relative_to(self.root)) for i in items}

    def run_cli(self, *argv, answer: str | None = None):
        out = io.StringIO()
        prompts: list[str] = []

        def fake_input(prompt: str) -> str:
            prompts.append(prompt)
            if answer is None:
                raise AssertionError("確認プロンプトは呼ばれないはず")
            return answer

        code = main(list(argv), settings=self.settings, input_fn=fake_input, out=out,
                    use_system_trash=False)
        return code, out.getvalue(), prompts


class ScanTests(Base):
    def test_logs_only_old_regular_files(self) -> None:
        make_file(self.lib / "Logs/old.log", 10)
        make_file(self.lib / "Logs/App/older.log", 30)
        make_file(self.lib / "Logs/new.log", 1)
        os.symlink(self.lib / "Logs/old.log", self.lib / "Logs/link.log")
        found = self.paths(scanners.scan_logs(self.settings))
        self.assertEqual(found, {"home/Library/Logs/old.log", "home/Library/Logs/App/older.log"})

    def test_temp_uses_newest_mtime_and_skips_protected(self) -> None:
        make_file(self.tmp / "stale/a.bin", 10)
        age_tree(self.tmp / "stale", 10)
        make_file(self.tmp / "mixed/old.bin", 10)
        make_file(self.tmp / "mixed/new.bin", 0)
        make_file(self.tmp / "com.apple.launchd.abc/file", 10)
        age_tree(self.tmp / "com.apple.launchd.abc", 10)
        make_file(self.tmp / "TemporaryItems/file", 10)
        age_tree(self.tmp / "TemporaryItems", 10)
        self.assertEqual(self.paths(scanners.scan_temp(self.settings)), {"T/stale"})

    def test_temp_skips_tree_with_special_file(self) -> None:
        # FIFO やソケットを含むディレクトリは使用中の可能性があるため対象外
        make_file(self.tmp / "svc/data", 10)
        os.mkfifo(self.tmp / "svc/pipe")
        age_tree(self.tmp / "svc", 10)
        self.assertEqual(scanners.scan_temp(self.settings), [])

    def protect(self, path: Path) -> None:
        """path に「変更できない」印を付ける（テスト後に外す）。"""
        os.chflags(path, stat.UF_IMMUTABLE)
        self.addCleanup(os.chflags, path, 0)

    def test_undeletable_flags_are_recognized(self) -> None:
        # 実際に印を付けられない環境でも判定を確かめられるよう、stat の結果を模した値で調べる
        from types import SimpleNamespace
        for flag in (stat.UF_IMMUTABLE, stat.SF_IMMUTABLE, stat.UF_NOUNLINK, stat.SF_NOUNLINK, 0x00080000):
            self.assertTrue(scanners.is_undeletable(SimpleNamespace(st_flags=flag)))
        self.assertFalse(scanners.is_undeletable(SimpleNamespace(st_flags=0)))
        self.assertFalse(scanners.is_undeletable(SimpleNamespace(st_flags=stat.UF_HIDDEN)))
        self.assertFalse(scanners.is_undeletable(SimpleNamespace()))  # st_flags がない環境

    def test_flagged_items_are_skipped_without_real_flags(self) -> None:
        # 実際に印を付けられない環境でも、各スキャンが印の判定を通ることを確かめる。
        # os.lstat の結果に、指定したパスだけ「消せない」印が付いているように見せる
        make_file(self.tmp / "flagged-file", 10)
        make_file(self.tmp / "holder/inner", 10)
        age_tree(self.tmp / "holder", 10)
        make_file(self.tmp / "stale", 10)
        make_file(self.lib / "Logs/locked/app.log", 30)
        make_file(self.lib / "Logs/open/app.log", 30)
        flagged = {str(self.tmp / "flagged-file"), str(self.tmp / "holder/inner"),
                   str(self.lib / "Logs/locked")}
        real_lstat = os.lstat

        class Flagged:
            """本物の結果に st_flags だけを足して見せる。"""
            def __init__(self, result):
                self._result = result
                self.st_flags = stat.SF_NOUNLINK

            def __getattr__(self, name):
                return getattr(self._result, name)

        def fake_lstat(path, *args, **kwargs):
            result = real_lstat(path, *args, **kwargs)
            return Flagged(result) if str(path) in flagged else result

        with mock.patch("maccleaner.scanners.os.lstat", side_effect=fake_lstat):
            found = self.paths(scanners.scan(self.settings, ("temp", "logs")))
        self.assertEqual(found, {"T/stale", "home/Library/Logs/open/app.log"})

    @unittest.skipUnless(hasattr(os, "chflags"), "chflags がない環境")
    def test_logs_under_immutable_folder_are_skipped(self) -> None:
        # 変更できない印の付いたフォルダの中のログは取り除けないので、検出しない
        make_file(self.lib / "Logs/locked/app.log", 30)
        make_file(self.lib / "Logs/locked/sub/deep.log", 30)
        make_file(self.lib / "Logs/open/app.log", 30)
        self.protect(self.lib / "Logs/locked")
        found = self.paths(scanners.scan(self.settings, ("logs",)))
        self.assertEqual(found, {"home/Library/Logs/open/app.log"})

    @unittest.skipUnless(hasattr(os, "chflags"), "chflags がない環境")
    def test_temp_skips_items_marked_undeletable(self) -> None:
        # システムが守っているフォルダ（消せない印つき）は、消そうとしても失敗するので検出しない
        make_file(self.tmp / "protected-dir/data", 10)
        age_tree(self.tmp / "protected-dir", 10)
        self.protect(self.tmp / "protected-dir")
        protected_file = make_file(self.tmp / "protected-file", 10)
        self.protect(protected_file)
        make_file(self.tmp / "holder/inner", 10)
        age_tree(self.tmp / "holder", 10)
        self.protect(self.tmp / "holder/inner")  # 中に 1 つでもあれば、フォルダごと対象外
        make_file(self.tmp / "stale", 10)
        self.assertEqual(self.paths(scanners.scan_temp(self.settings)), {"T/stale"})

    @unittest.skipUnless(hasattr(os, "chflags"), "chflags がない環境")
    def test_scan_skips_undeletable_log_file(self) -> None:
        log = make_file(self.lib / "Logs/locked.log", 30)
        self.protect(log)
        make_file(self.lib / "Logs/old.log", 30)
        found = self.paths(scanners.scan(self.settings, ("logs",)))
        self.assertEqual(found, {"home/Library/Logs/old.log"})

    def test_caches_age_threshold(self) -> None:
        make_file(self.lib / "Caches/com.example.old/data", 60)
        age_tree(self.lib / "Caches/com.example.old", 60)
        make_file(self.lib / "Caches/com.example.recent/data", 5)
        make_file(self.lib / "Caches/com.apple.Safari/data", 60)
        age_tree(self.lib / "Caches/com.apple.Safari", 60)
        self.assertEqual(self.paths(scanners.scan_caches(self.settings)),
                         {"home/Library/Caches/com.example.old"})

    def test_orphans_excludes_referenced(self) -> None:
        prefs = self.lib / "Preferences"
        self.add_app("Installed", "com.example.Installed")
        self.add_app("Nested", "com.vendor.nested", parent=self.apps / "Vendor")
        with open(self.lib / "LaunchAgents/agent.plist", "wb") as fh:
            plistlib.dump({"Label": "org.daemon.service"}, fh)

        make_file(prefs / "com.gone.app.plist", 90)               # 未参照 → 検出
        make_file(prefs / "com.example.installed.plist", 90)      # アプリあり（大文字小文字違い）
        make_file(prefs / "com.example.Installed.helper.plist", 90)  # 接頭辞一致
        make_file(prefs / "com.vendor.nested.plist", 90)          # 下の階層のアプリ
        make_file(prefs / "org.daemon.service.plist", 90)         # launchd Label
        make_file(prefs / "com.gone.recent.plist", 3)             # 最近更新
        make_file(prefs / "com.apple.finder.plist", 90)           # Apple 純正
        make_file(prefs / "loginwindow.plist", 90)                # 逆ドメイン形式でない
        make_file(self.lib / "Saved Application State/com.gone.app.savedState/w.plist", 90)
        age_tree(self.lib / "Saved Application State/com.gone.app.savedState", 90)

        found = self.paths(scanners.scan_orphans(self.settings))
        self.assertEqual(found, {
            "home/Library/Preferences/com.gone.app.plist",
            "home/Library/Saved Application State/com.gone.app.savedState",
        })

    def test_risk_levels(self) -> None:
        make_file(self.lib / "Logs/old.log", 10)
        make_file(self.lib / "Caches/com.example.old/data", 60)
        age_tree(self.lib / "Caches/com.example.old", 60)
        make_file(self.tmp / "recent.bin", 4)     # 一時ファイルは古さにかかわらず「判断できない」
        make_file(self.tmp / "ancient.bin", 20)
        make_file(self.lib / "Preferences/com.gone.app.plist", 90)  # 設定 → 悪影響の可能性
        make_file(self.lib / "Saved Application State/com.gone.app.savedState/w.plist", 90)
        age_tree(self.lib / "Saved Application State/com.gone.app.savedState", 90)

        risks = {i.path.name: i.risk for i in scanners.scan(self.settings)}
        self.assertEqual(risks, {
            "old.log": scanners.RISK_SAFE,
            "com.example.old": scanners.RISK_SAFE,
            "recent.bin": scanners.RISK_UNKNOWN,
            "ancient.bin": scanners.RISK_UNKNOWN,
            "com.gone.app.plist": scanners.RISK_CAUTION,
            "com.gone.app.savedState": scanners.RISK_SAFE,
        })
        self.assertTrue(all(i.risk_note for i in scanners.scan(self.settings)))

    def add_agent(self, name: str, **keys) -> Path:
        path = self.lib / "LaunchAgents" / f"{name}.plist"
        with open(path, "wb") as fh:
            plistlib.dump({"Label": name, **keys}, fh)
        return path

    def test_launchagents_only_missing_program(self) -> None:
        existing = make_file(self.root / "bin/tool", 1)
        self.add_agent("com.gone.agent", Program=str(self.root / "bin/missing"))
        self.add_agent("com.gone.args", ProgramArguments=[str(self.root / "bin/missing2"), "-x"])
        self.add_agent("com.live.agent", ProgramArguments=[str(existing)])
        self.add_agent("com.relative.agent", ProgramArguments=["tool"])        # PATH 頼みは判定しない
        self.add_agent("com.volume.agent", Program="/Volumes/NoSuchVolume-maccleaner/tool")  # 未接続
        self.add_agent("com.nokeys.agent")                                       # 起動先の指定なし
        self.add_agent("com.apple.fake", Program=str(self.root / "bin/missing"))  # Apple 純正は対象外
        (self.lib / "LaunchAgents/broken.plist").write_bytes(b"not a plist")
        items = scanners.scan_launchagents(self.settings)
        self.assertEqual({i.path.name for i in items}, {"com.gone.agent.plist", "com.gone.args.plist"})
        self.assertTrue(all(i.risk == scanners.RISK_SAFE for i in items))

    def test_agent_with_unreadable_program_dir_is_kept(self) -> None:
        # 権限がなく起動先を確かめられない場合は、機能しないとは判定しない。
        # 実行する利用者の権限に左右されないよう、起動先の確認だけを権限エラーに差し替える
        target = str(self.root / "locked/tool")
        self.add_agent("com.locked.agent", Program=target)
        real_stat = os.stat

        def fake_stat(path, *args, **kwargs):
            if str(path) == target:
                raise PermissionError(13, "Permission denied", target)
            return real_stat(path, *args, **kwargs)

        with mock.patch("maccleaner.refs.os.stat", fake_stat):
            self.assertEqual(scanners.scan_launchagents(self.settings), [])
        # 差し替えをやめると、同じ設定は「起動先が存在しない」として検出される
        self.assertEqual([i.path.name for i in scanners.scan_launchagents(self.settings)],
                         ["com.locked.agent.plist"])

    def test_agent_with_unusable_program_path_is_kept(self) -> None:
        # パスとして扱えない値（NUL を含む）でもスキャンは止まらず、設定は残す
        # NUL を含む文字列はバイナリ形式の plist にしか書けない
        with open(self.lib / "LaunchAgents/com.nul.agent.plist", "wb") as fh:
            plistlib.dump({"Label": "com.nul.agent", "Program": "/bin/to\x00ol"}, fh,
                          fmt=plistlib.FMT_BINARY)
        self.assertEqual(scanners.scan_launchagents(self.settings), [])

    def test_system_launchd_labels_are_always_references(self) -> None:
        # システム側の launchd 設定は、起動先が見つからなくても参照元として数える
        system = self.root / "SystemLaunchDaemons"
        system.mkdir()
        with open(system / "com.sysvendor.daemon.plist", "wb") as fh:
            plistlib.dump({"Label": "com.sysvendor.daemon",
                           "Program": str(self.root / "bin/missing")}, fh)
        self.settings.launchd_dirs.append(system)
        make_file(self.lib / "Preferences/com.sysvendor.daemon.plist", 90)
        self.assertEqual(scanners.scan_orphans(self.settings), [])

    def test_broken_agent_does_not_keep_settings_alive(self) -> None:
        # 機能しない自動起動の設定は参照元に数えず、同じアプリの設定を検出できる
        self.add_agent("com.gone.app", Program=str(self.root / "bin/missing"))
        self.add_agent("org.live.app", Program="/bin/sh")
        make_file(self.lib / "Preferences/com.gone.app.plist", 90)
        make_file(self.lib / "Preferences/org.live.app.plist", 90)
        self.assertEqual(self.paths(scanners.scan_orphans(self.settings)),
                         {"home/Library/Preferences/com.gone.app.plist"})

    def test_byhost_preferences(self) -> None:
        byhost = self.lib / "Preferences/ByHost"
        self.add_app("Installed", "com.example.Installed")
        make_file(byhost / "com.gone.app.0A1B2C3D-1111-2222-3333-0123456789AB.plist", 90)
        make_file(byhost / "com.gone.other.a1b2c3d4e5f6.plist", 90)
        make_file(byhost / "com.example.Installed.0A1B2C3D-1111-2222-3333-0123456789AB.plist", 90)
        make_file(byhost / "com.apple.dock.0A1B2C3D-1111-2222-3333-0123456789AB.plist", 90)
        make_file(byhost / "com.gone.recent.a1b2c3d4e5f6.plist", 2)
        items = scanners.scan_orphans(self.settings)
        self.assertEqual({i.path.name for i in items}, {
            "com.gone.app.0A1B2C3D-1111-2222-3333-0123456789AB.plist",
            "com.gone.other.a1b2c3d4e5f6.plist",
        })
        self.assertTrue(all(i.risk == scanners.RISK_CAUTION for i in items))

        # Spotlight には、Mac の識別子を除いたバンドル ID で問い合わせる。
        # 識別子の除去が壊れると問い合わせが一致せず、アプリがあるのに検出されてしまう
        asked: list[str] = []

        def spotlight(bundle_id: str) -> bool:
            asked.append(bundle_id)
            return bundle_id in ("com.gone.app", "com.gone.other")

        self.assertEqual(scanners.scan_orphans(self.settings, spotlight=spotlight), [])
        self.assertEqual(sorted(asked), ["com.gone.app", "com.gone.other"])

    def test_leftovers(self) -> None:
        self.add_app("Installed", "com.example.Installed")
        support = self.lib / "Application Support"
        for rel in ("com.gone.app/data.db", "com.example.Installed/data.db", "Google/Chrome/x",
                    "com.apple.TCC/x"):
            make_file(support / rel, 90)
        make_file(support / "com.gone.recent/data.db", 2)
        make_file(self.lib / "HTTPStorages/com.gone.app/httpstorages.sqlite", 90)
        make_file(self.lib / "WebKit/com.gone.app/WebsiteData/x", 90)
        make_file(self.lib / "Cookies/com.gone.app.binarycookies", 90)
        make_file(self.lib / "Cookies/com.example.Installed.binarycookies", 90)
        make_file(self.lib / "Cookies/unrelated.txt", 90)
        for name in ("Application Support", "HTTPStorages", "WebKit"):
            age_tree(self.lib / name, 90)
        make_file(support / "com.gone.recent/data.db", 2)  # age_tree で古くなった分を戻す

        items = scanners.scan_leftovers(self.settings)
        self.assertEqual(self.paths(items), {
            "home/Library/Application Support/com.gone.app",
            "home/Library/HTTPStorages/com.gone.app",
            "home/Library/WebKit/com.gone.app",
            "home/Library/Cookies/com.gone.app.binarycookies",
        })
        self.assertTrue(all(i.risk == scanners.RISK_UNKNOWN for i in items))

    def test_new_locations_can_be_trashed(self) -> None:
        agent = self.add_agent("com.gone.agent", Program=str(self.root / "bin/missing"))
        data = make_file(self.lib / "Application Support/com.gone.app/data.db", 90).parent
        for path in (agent, data):
            move_to_trash(path, self.settings, use_system_trash=False)
            self.assertFalse(path.exists())

    def test_orphans_spotlight_hit_is_kept(self) -> None:
        make_file(self.lib / "Preferences/com.gone.app.plist", 90)
        self.assertEqual(scanners.scan_orphans(self.settings, spotlight=lambda _id: True), [])

    def test_is_referenced_prefix_and_vendor(self) -> None:
        known = {"com.example.app"}
        self.assertTrue(is_referenced("com.example.app.Helper", known))
        self.assertTrue(is_referenced("com.example", known))
        # 同じベンダーのアプリが残っていれば参照ありとして残す
        self.assertTrue(is_referenced("com.example.other", known))
        self.assertFalse(is_referenced("com.sample.app", known))
        self.assertFalse(is_referenced("com.examples.app", known))


APPLEDOUBLE = b"\x00\x05\x16\x07" + b"\x00" * 60


class MacFilesTests(Base):
    """利用者が指定した場所の Mac 特有のファイルと、除外の指定。"""

    def setUp(self) -> None:
        super().setUp()
        self.disk = self.root / "disk"
        self.store = make_file(self.disk / "photos/.DS_Store", 1)
        self.double = make_file(self.disk / "photos/._a.jpg", 1, APPLEDOUBLE)
        self.photo = make_file(self.disk / "photos/a.jpg", 1)
        self.settings.mac_targets = [self.disk]

    def found(self) -> set[str]:
        return {str(i.path.relative_to(self.disk)) for i in scanners.scan(self.settings, ("macfiles",))}

    def test_finds_ds_store_and_appledouble_only(self) -> None:
        make_file(self.disk / "photos/._notes", 1, b"just a text file")  # 名前だけ似ている別のファイル
        make_file(self.disk / "docs/readme.txt", 1)
        self.assertEqual(self.found(), {"photos/.DS_Store", "photos/._a.jpg"})

    def test_nothing_is_searched_without_targets(self) -> None:
        self.settings.mac_targets = []
        self.assertEqual(scanners.scan(self.settings), [])

    def test_risk_levels(self) -> None:
        risks = {i.path.name: i.risk for i in scanners.scan(self.settings, ("macfiles",))}
        self.assertEqual(risks, {".DS_Store": scanners.RISK_SAFE, "._a.jpg": scanners.RISK_CAUTION})

    def test_skips_bundles_repositories_and_links(self) -> None:
        make_file(self.disk / "Tool.app/Contents/.DS_Store", 1)
        make_file(self.disk / "repo/.git/.DS_Store", 1)
        make_file(self.disk / ".Trashes/501/.DS_Store", 1)
        outside = make_file(self.root / "elsewhere/.DS_Store", 1)
        os.symlink(outside.parent, self.disk / "link")
        self.assertEqual(self.found(), {"photos/.DS_Store", "photos/._a.jpg"})

    def test_excluded_folder_is_not_searched(self) -> None:
        make_file(self.disk / "work/.DS_Store", 1)
        self.settings.excludes = [self.disk / "photos"]
        self.assertEqual(self.found(), {"work/.DS_Store"})

    def test_exclude_applies_to_other_categories(self) -> None:
        make_file(self.lib / "Logs/keep/app.log", 30)
        make_file(self.lib / "Logs/other/app.log", 30)
        self.settings.excludes = [self.lib / "Logs/keep"]
        found = self.paths(scanners.scan(self.settings, ("logs",)))
        self.assertEqual(found, {"home/Library/Logs/other/app.log"})

    def test_folder_containing_excluded_place_is_not_listed_or_removed(self) -> None:
        # キャッシュの中のサブフォルダを除外したら、それを含む親フォルダも候補に出さない
        # （親を消すと、除外したサブフォルダも一緒に消えるため）
        make_file(self.lib / "Caches/com.example.app/keep/data", 60)
        make_file(self.lib / "Caches/com.example.app/other", 60)
        age_tree(self.lib / "Caches/com.example.app", 60)
        make_file(self.lib / "Caches/com.example.gone/data", 60)
        age_tree(self.lib / "Caches/com.example.gone", 60)
        self.settings.excludes = [self.lib / "Caches/com.example.app/keep"]
        found = self.paths(scanners.scan(self.settings, ("caches",)))
        self.assertEqual(found, {"home/Library/Caches/com.example.gone"})
        # 一覧を経ずに直接渡されても、削除の検査で止める
        parent = self.lib / "Caches/com.example.app"
        results = delete_many([parent], self.settings)
        self.assertIn("除外に指定された場所", results[0][2])
        with self.assertRaises(TrashError):
            move_to_trash(parent, self.settings, use_system_trash=False)
        self.assertTrue((parent / "keep/data").exists())

    def test_excluding_a_subfolder_keeps_its_siblings_searchable(self) -> None:
        # 深い場所を除外しても、途中のフォルダの除外していない部分は探す
        make_file(self.disk / "photos/Albums/Keep/.DS_Store", 1)
        make_file(self.disk / "photos/Albums/Other/.DS_Store", 1)
        for spelling in ("photos/Albums/Keep", "photos/albums/KEEP"):
            exclude = self.disk / spelling
            if not exclude.exists():
                continue  # 大文字と小文字を区別するディスクでは、別の綴りの場所は存在しない
            self.settings.excludes = [exclude]
            self.assertEqual(self.found(), {"photos/.DS_Store", "photos/._a.jpg",
                                            "photos/Albums/Other/.DS_Store"}, spelling)

    def test_exclude_written_in_different_case_still_protects(self) -> None:
        # 大文字と小文字を区別しないディスクでは、同じ場所を別の綴りで指定できる。
        # 綴りが違っても同じ場所として扱い、それを含む親フォルダを守る
        make_file(self.lib / "Caches/com.example.App/keep/data", 60)
        age_tree(self.lib / "Caches/com.example.App", 60)
        other_spelling = self.lib / "Caches/com.example.app/KEEP"
        if not other_spelling.exists():
            self.skipTest("大文字と小文字を区別するディスク")
        self.settings.excludes = [other_spelling]
        parent = self.lib / "Caches/com.example.App"
        self.assertEqual(scanners.scan(self.settings, ("caches",)), [])
        results = delete_many([parent, parent / "keep"], self.settings)
        self.assertTrue(all("除外に指定された場所" in r[2] for r in results))
        with self.assertRaises(TrashError):
            move_to_trash(parent, self.settings, use_system_trash=False)
        self.assertTrue((parent / "keep/data").exists())

    def test_unreadable_ds_store_can_still_be_removed(self) -> None:
        # 読み取り権限のない .DS_Store も、名前で認めるので消去できる
        os.chmod(self.store, 0o000)
        results = delete_many([self.store], self.settings)
        self.assertEqual(results[0][1], "deleted")

    def test_lookalike_file_cannot_be_removed(self) -> None:
        # ._ で始まるだけの普通のファイルは、検出されないだけでなく、直接渡されても削除しない
        notes = make_file(self.disk / "photos/._notes", 1, b"just a text file")
        results = delete_many([notes], self.settings)
        self.assertIn("Mac 特有のファイルと確認できない", results[0][2])
        with self.assertRaises(TrashError):
            move_to_trash(notes, self.settings, use_system_trash=False)
        self.assertTrue(notes.exists())

    def test_protected_place_given_as_target_is_not_searched(self) -> None:
        # .git やアプリの中を直接指定しても探さず、直接渡されても削除しない
        in_git = make_file(self.disk / "repo/.git/.DS_Store", 1)
        in_app = make_file(self.disk / "Tool.app/Contents/Resources/.DS_Store", 1)
        self.settings.mac_targets = [self.disk / "repo/.git", self.disk / "Tool.app/Contents"]
        self.assertEqual(scanners.scan(self.settings, ("macfiles",)), [])
        results = delete_many([in_git, in_app], self.settings)
        self.assertEqual([r[1] for r in results], [None, None])
        self.assertTrue(in_git.exists() and in_app.exists())

    def test_exclude_given_through_a_link_still_applies(self) -> None:
        os.symlink(self.disk / "photos", self.root / "alias")
        self.settings.excludes = [self.root / "alias"]
        self.assertEqual(self.found(), set())

    def test_mac_files_can_be_deleted_and_other_files_cannot(self) -> None:
        results = delete_many([self.store, self.double, self.photo], self.settings)
        self.assertEqual([r[1] for r in results], ["deleted", "deleted", None])
        self.assertIn("許可された場所の外", results[2][2])
        self.assertFalse(self.store.exists() or self.double.exists())
        self.assertTrue(self.photo.exists())

    def test_mac_files_can_be_moved_to_trash(self) -> None:
        move_to_trash(self.store, self.settings, use_system_trash=False)
        self.assertFalse(self.store.exists())
        self.assertTrue((self.settings.trash_dir / ".DS_Store").exists())

    def test_folder_with_mac_file_name_is_rejected(self) -> None:
        # 名前が ._ で始まっていても、フォルダは扱わない（中身ごと消してしまうため）
        inner = make_file(self.disk / "._bundle/data", 1)
        results = delete_many([self.disk / "._bundle"], self.settings)
        self.assertIn("通常のファイルではない", results[0][2])
        with self.assertRaises(TrashError):
            move_to_trash(self.disk / "._bundle", self.settings, use_system_trash=False)
        self.assertTrue(inner.exists())

    def test_mac_file_outside_targets_is_rejected(self) -> None:
        outside = make_file(self.root / "elsewhere/.DS_Store", 1)
        with self.assertRaises(TrashError):
            ensure_allowed(outside, self.settings)
        results = delete_many([outside], self.settings)
        self.assertIsNone(results[0][1])
        self.assertTrue(outside.exists())

    def test_link_named_like_mac_file_is_not_followed(self) -> None:
        os.symlink(self.photo, self.disk / "photos/._link")
        results = delete_many([self.disk / "photos/._link"], self.settings)
        self.assertIsNone(results[0][1])
        self.assertTrue(self.photo.exists())

    def run_main(self, *argv, answer: str = "y"):
        out = io.StringIO()
        code = main(list(argv), settings=self.settings, input_fn=lambda _prompt: answer, out=out,
                    use_system_trash=False)
        return code, out.getvalue()

    def test_cli_cleans_mac_files_in_given_folder(self) -> None:
        self.settings.mac_targets = []
        code, out = self.run_main("clean", "-c", "macfiles", "--mac-files-in", str(self.disk))
        self.assertEqual(code, 0)
        self.assertIn("Mac 特有のファイル: 2 件", out)
        self.assertFalse(self.store.exists() or self.double.exists())
        self.assertTrue(self.photo.exists())

    def test_cli_exclude_option(self) -> None:
        self.settings.mac_targets = []
        code, out = self.run_main("scan", "--json", "--mac-files-in", str(self.disk),
                                  "--exclude", str(self.disk / "photos"))
        self.assertEqual((code, json.loads(out)), (0, []))

    def test_cli_rejects_missing_target(self) -> None:
        with self.assertRaises(SystemExit):
            self.run_main("scan", "--mac-files-in", str(self.root / "nope"))


def log_name(command: str, days_ago: float, pid: int = 1) -> str:
    """RunLog と同じ形の、days_ago 日前の日時を持つログの名前。"""
    stamp = (datetime.now() - timedelta(days=days_ago)).strftime("%Y%m%d_%H%M%S")
    return f"{stamp}_{command}_{pid}.jsonl"


class NoticesTests(Base):
    """スキャン中に読めなかった場所の収集。"""

    def setUp(self) -> None:
        super().setUp()
        self.disk = self.root / "disk"
        self.store = make_file(self.disk / "photos/.DS_Store", 1)
        self.locked = self.disk / "locked"
        make_file(self.locked / ".DS_Store", 1)
        self.settings.mac_targets = [self.disk]

    def lock(self, path: Path) -> None:
        if os.geteuid() == 0:
            self.skipTest("root ではアクセス許可の検査が効かない")
        os.chmod(path, 0)
        # 後片付け（一時フォルダの削除）ができるよう、テスト後に権限を戻す
        self.addCleanup(os.chmod, path, 0o755)

    def test_unreadable_folder_is_noticed_and_others_are_found(self) -> None:
        self.lock(self.locked)
        notices = scanners.Notices()
        items = scanners.scan(self.settings, ("macfiles",), notices=notices)
        self.assertEqual([i.path for i in items], [self.store])
        self.assertEqual(notices.total, 1)
        self.assertEqual(notices.items, [{"path": str(self.locked), "message": "アクセスが許可されていません"}])

    def test_unreadable_cache_folder_is_noticed(self) -> None:
        cache = self.lib / "Caches/com.example.locked"
        make_file(cache / "data", 60)
        age_tree(cache, 60)
        old = make_file(self.lib / "Caches/com.example.old/data", 60)
        age_tree(old.parent, 60)
        self.lock(cache)
        notices = scanners.Notices()
        items = scanners.scan(self.settings, ("caches",), notices=notices)
        self.assertEqual([i.path for i in items], [old.parent])
        self.assertEqual([n["path"] for n in notices.items], [str(cache)])

    def test_missing_places_are_not_noticed(self) -> None:
        # Application Support などは擬似ホームに存在しない。存在しないのは異常ではない
        shutil.rmtree(self.lib / "Caches")
        self.settings.tmp_dir = self.root / "no-such-tmp"
        self.settings.mac_targets = [self.root / "no-such-disk"]
        notices = scanners.Notices()
        scanners.scan(self.settings, notices=notices)
        self.assertEqual((notices.total, notices.items), (0, []))

    def test_scan_without_notices_still_works(self) -> None:
        self.lock(self.locked)
        self.assertEqual([i.path for i in scanners.scan(self.settings, ("macfiles",))], [self.store])

    def ordered_scandir(self, reverse: bool):
        """os.scandir を、名前順（reverse なら逆順）に項目を返すものに差し替える。

        tree_stats の結果が、ファイルシステムの列挙順序に左右されないことを確かめるため。
        """
        real = os.scandir

        class Ordered:
            def __init__(self, path) -> None:
                with real(path) as it:  # 一覧を取得できない場合は本物と同じ例外を出す
                    self.entries = sorted(it, key=lambda e: e.name, reverse=reverse)

            def __enter__(self):
                return iter(self.entries)

            def __exit__(self, *exc) -> None:
                return None

        return mock.patch.object(scanners.os, "scandir", Ordered)

    def test_unreadable_folder_after_special_file_is_noticed(self) -> None:
        # 特殊ファイル（FIFO）で候補から外れることが決まった後も、
        # 同じツリーの権限のないサブフォルダは「読めなかった場所」に入る
        cache = self.lib / "Caches/com.example.mixed"
        make_file(cache / "data", 60)
        os.mkfifo(cache / "pipe")
        locked = cache / "sub"
        make_file(locked / "data", 60)
        age_tree(cache, 60)
        self.lock(locked)
        # "pipe" と "sub" のどちらが先に列挙されても同じ結果になること
        for reverse in (False, True):
            with self.subTest(reverse=reverse), self.ordered_scandir(reverse):
                notices = scanners.Notices()
                items = scanners.scan(self.settings, ("caches",), notices=notices)
                self.assertEqual(items, [])
                self.assertEqual([n["path"] for n in notices.items], [str(locked)])
                # notices を渡さない場合も、候補にならないことは変わらない
                self.assertIsNone(scanners.tree_stats(cache))

    def test_unreadable_app_folder_is_noticed(self) -> None:
        # アプリを探す場所が読めないと「参照元なし」と誤判定し得るので知らせる。存在しない場所は知らせない
        locked_apps = self.root / "LockedApps"
        locked_apps.mkdir()
        locked_agents = self.root / "LockedAgents"
        locked_agents.mkdir()
        self.settings.app_dirs = [self.apps, locked_apps, self.root / "no-such-apps"]
        self.settings.launchd_dirs = [self.lib / "LaunchAgents", locked_agents,
                                      self.root / "no-such-agents"]
        self.add_app("Visible", "com.example.visible")
        self.lock(locked_apps)
        self.lock(locked_agents)
        notices = scanners.Notices()
        scanners.scan(self.settings, ("orphans", "leftovers"), notices=notices)
        self.assertEqual(sorted(n["path"] for n in notices.items),
                         sorted([str(locked_apps), str(locked_agents)]))
        self.assertEqual(notices.total, 2)  # orphans と leftovers で 2 回調べても 1 回だけ数える

    def test_limit_and_total(self) -> None:
        notices = scanners.Notices()
        error = PermissionError(13, "Permission denied")
        for n in range(scanners.MAX_NOTICES + 50):
            notices.add(f"/x/{n}", error)
        notices.add("/x/0", error)  # 同じ場所は 1 回だけ
        notices.add("/x/gone", FileNotFoundError(2, "No such file"))
        self.assertEqual(scanners.MAX_NOTICES, 200)
        self.assertEqual(len(notices.items), 200)
        self.assertEqual(notices.total, 250)
        self.assertEqual(notices.overflow, 50)

    def test_watched_failure_after_limit_is_counted(self) -> None:
        # 指定した場所の配下の失敗が、保持上限の後に初めて現れても数える
        notices = scanners.Notices(watch=[Path("/Volumes/USB/")])
        error = PermissionError(13, "Permission denied")
        for n in range(scanners.MAX_NOTICES):
            notices.add(f"/x/{n}", error)
        self.assertEqual(notices.watched_total, 0)
        notices.add("/Volumes/USB/photos/locked", error)
        notices.add("/Volumes/USB/photos/locked", error)  # 上限の後の重複も 1 回だけ
        self.assertEqual(len(notices.items), scanners.MAX_NOTICES)
        self.assertEqual(notices.watched_total, 1)
        notices.add("/Volumes/USB", error)  # 場所そのもの
        self.assertEqual(notices.watched_total, 2)

    def test_watch_does_not_match_name_prefix(self) -> None:
        # /Volumes/USB は /Volumes/USB2 の配下ではない。末尾の区切りの有無にも左右されない
        for root in ("/Volumes/USB", "/Volumes/USB/"):
            with self.subTest(root=root):
                notices = scanners.Notices(watch=[root])
                error = PermissionError(13, "Permission denied")
                notices.add("/Volumes/USB2/locked", error)
                notices.add("/Volumes/USB2", error)
                self.assertEqual((notices.total, notices.watched_total), (2, 0))
                notices.add("/Volumes/USB/locked", error)
                self.assertEqual(notices.watched_total, 1)

    def test_launchd_listing_failure_is_noticed(self) -> None:
        # 開けた後、列挙の途中で失敗した場合も知らせる（glob は黙って空を返していた）
        agents = self.root / "SystemAgents"
        agents.mkdir()
        (agents / "com.example.agent.plist").write_bytes(plistlib.dumps({"Label": "com.example.Agent"}))
        self.settings.launchd_dirs = [agents]
        # 正常時はラベルとファイル名が得られ、何も知らせない
        notices = scanners.Notices()
        self.assertEqual(refs.launchd_labels(self.settings, notices), {"com.example.agent"})
        self.assertEqual(notices.total, 0)
        real = os.scandir

        class Failing:
            def __init__(self, path) -> None:
                self.inner = real(path)

            def __enter__(self):
                def entries():
                    raise PermissionError(13, "Permission denied", str(agents))
                    yield  # 反復を始めた時点で失敗する生成器にする
                return entries()

            def __exit__(self, *exc) -> None:
                self.inner.close()

        notices = scanners.Notices()
        with mock.patch.object(refs.os, "scandir", Failing):
            labels = refs.launchd_labels(self.settings, notices)
        self.assertEqual(labels, set())
        self.assertEqual(notices.items, [{"path": str(agents), "message": "アクセスが許可されていません"}])

    def test_messages(self) -> None:
        notices = scanners.Notices()
        notices.add("/a", OSError(1, "Operation not permitted"))  # EPERM
        notices.add("/b", OSError(5, "Input/output error"))
        notices.add("/c", OSError("理由不明"))
        self.assertEqual([n["message"] for n in notices.items],
                         ["アクセスが許可されていません", os.strerror(5), "理由不明"])


class TrashTests(Base):
    def test_rejects_outside_allowed_roots(self) -> None:
        outside = make_file(self.home / "Documents/keep.txt", 90)
        with self.assertRaises(TrashError):
            move_to_trash(outside, self.settings, use_system_trash=False)
        self.assertTrue(outside.exists())
        with self.assertRaises(TrashError):
            ensure_allowed(self.lib / "Caches", self.settings)  # 許可された場所そのもの

    def test_rejects_symlinked_parent_escape(self) -> None:
        target = make_file(self.home / "Documents/keep.txt", 90)
        os.symlink(self.home / "Documents", self.lib / "Caches/link")
        with self.assertRaises(TrashError):
            move_to_trash(self.lib / "Caches/link/keep.txt", self.settings,
                          use_system_trash=False)
        self.assertTrue(target.exists())

    def test_moves_into_trash_without_overwriting(self) -> None:
        make_file(self.home / ".Trash/old.log", 1, b"existing")
        src = make_file(self.lib / "Logs/old.log", 10, b"new")
        move_to_trash(src, self.settings, use_system_trash=False)
        self.assertFalse(src.exists())
        self.assertEqual((self.home / ".Trash/old.log").read_bytes(), b"existing")
        self.assertEqual((self.home / ".Trash/old 1.log").read_bytes(), b"new")


class DeleteTests(Base):
    def test_deletes_files_and_directories_without_trash(self) -> None:
        log = make_file(self.lib / "Logs/old.log", 10)
        cache = make_file(self.lib / "Caches/com.example.old/sub/data", 60).parent.parent
        results = delete_many([log, cache], self.settings)
        self.assertEqual([(m, e) for _p, m, e in results], [("deleted", None)] * 2)
        self.assertFalse(log.exists() or cache.exists())
        self.assertFalse((self.home / ".Trash").exists())

    def test_rejects_outside_allowed_roots_and_continues(self) -> None:
        outside = make_file(self.home / "Documents/keep.txt", 90)
        log = make_file(self.lib / "Logs/old.log", 10)
        results = delete_many([outside, self.lib / "Caches", log], self.settings)
        self.assertEqual([m for _p, m, _e in results], [None, None, "deleted"])
        self.assertTrue(outside.exists() and (self.lib / "Caches").is_dir())
        self.assertFalse(log.exists())

    def test_symlink_is_removed_but_target_kept(self) -> None:
        # 項目がリンクなら、消すのはリンクだけ。リンク先（許可範囲の外）は残す
        target_dir = self.home / "Documents"
        target_file = make_file(target_dir / "keep.txt", 90)
        dir_link = self.lib / "Caches/dirlink"
        file_link = self.lib / "Logs/filelink.log"
        os.symlink(target_dir, dir_link)
        os.symlink(target_file, file_link)
        results = delete_many([dir_link, file_link], self.settings)
        self.assertEqual([m for _p, m, _e in results], ["deleted", "deleted"])
        self.assertFalse(os.path.lexists(dir_link) or os.path.lexists(file_link))
        self.assertTrue(target_file.exists())

    def test_links_inside_directory_are_not_followed(self) -> None:
        target = make_file(self.home / "Documents/keep.txt", 90)
        cache = self.lib / "Caches/com.example.old"
        make_file(cache / "data", 60)
        os.symlink(self.home / "Documents", cache / "link-to-documents")
        delete_many([cache], self.settings)
        self.assertFalse(cache.exists())
        self.assertTrue(target.exists())

    def test_folder_swapped_for_link_after_check_is_not_followed(self) -> None:
        # 検査の後で途中のフォルダがリンクに差し替えられた状況を再現する:
        # 検査結果（許可された場所と相対の要素）は正しいまま、実際の途中の要素がリンクになっている
        target = make_file(self.home / "Documents/keep.txt", 90)
        caches = Path(os.path.realpath(self.lib / "Caches"))
        os.symlink(self.home / "Documents", caches / "swapped")
        # _check（事前の検査）は差し替え前に通った、という状況にする
        with mock.patch("maccleaner.trash._check"), \
                mock.patch("maccleaner.trash._locate",
                           return_value=(caches, ("swapped", "keep.txt"))):
            results = delete_many([caches / "swapped" / "keep.txt"], self.settings)
        self.assertIsNone(results[0][1])
        self.assertIn("消去できませんでした", results[0][2])
        self.assertTrue(target.exists())

    def test_allowed_root_replaced_by_link_is_not_followed(self) -> None:
        # 許可された場所そのもの（Caches）がリンクに差し替えられていたら、リンク先を消さない
        target = make_file(self.home / "Documents/keep.txt", 90)
        os.rename(self.lib / "Caches", self.lib / "Caches.moved")
        os.symlink(self.home / "Documents", self.lib / "Caches")
        results = delete_many([self.lib / "Caches/keep.txt"], self.settings)
        self.assertIsNone(results[0][1])
        self.assertIn("消去できませんでした", results[0][2])
        self.assertTrue(target.exists())

    def test_anchor_redirected_after_scan_is_not_followed(self) -> None:
        # スキャンの後で、起点（ホーム）が別の場所を指すリンクに差し替えられた場合。
        # スキャン前に確定した起点を使うので、差し替え先のファイルは消さない
        anchors = resolve_anchors(self.settings)
        other = self.home.parent / "other-home"
        target = make_file(other / "Library/Caches/old.bin", 90)
        os.rename(self.home, self.home.parent / "home.moved")
        os.symlink(other, self.home)
        results = delete_many([self.lib / "Caches/old.bin"], self.settings, anchors)
        self.assertIsNone(results[0][1])
        self.assertIn("消去できませんでした", results[0][2])
        self.assertTrue(target.exists())

    def test_item_replaced_just_before_deletion_is_kept(self) -> None:
        # 確認した時の控え（identity）と違うものが同じパスにあれば消さない
        first = make_file(self.lib / "Caches/a.bin", 90)
        identity = (os.lstat(first).st_dev, os.lstat(first).st_ino)
        replacement = make_file(self.lib / "Caches/b.bin", 90, b"new content")
        os.replace(replacement, first)
        results = delete_many([first], self.settings, identities={first: identity})
        self.assertIsNone(results[0][1])
        self.assertIn("置き換わっている", results[0][2])
        self.assertEqual(first.read_bytes(), b"new content")

    def test_ancestor_replaced_by_link_after_resolution_is_not_followed(self) -> None:
        # 起点を解決した後で、その上位がリンクに差し替えられた状況を再現する
        target = make_file(self.lib / "Caches/old.bin", 90)
        real_home = Path(os.path.realpath(self.home))
        alias = real_home.parent / (real_home.name + "-alias")
        os.symlink(real_home, alias)
        self.addCleanup(os.unlink, alias)
        with mock.patch("maccleaner.trash._locate",
                        return_value=(alias, ("Library", "Caches", "old.bin"))):
            results = delete_many([self.lib / "Caches/old.bin"], self.settings)
        self.assertIsNone(results[0][1])
        self.assertIn("消去できませんでした", results[0][2])
        self.assertTrue(target.exists())

    def test_symlinked_parent_escape_is_rejected(self) -> None:
        target = make_file(self.home / "Documents/keep.txt", 90)
        os.symlink(self.home / "Documents", self.lib / "Caches/link")
        results = delete_many([self.lib / "Caches/link/keep.txt"], self.settings)
        self.assertIsNone(results[0][1])
        self.assertTrue(target.exists())


class CliTests(Base):
    def setUp(self) -> None:
        super().setUp()
        self.old_log = make_file(self.lib / "Logs/old.log", 10)
        self.orphan = make_file(self.lib / "Preferences/com.gone.app.plist", 90)

    def logs(self) -> list[dict]:
        records = []
        for path in sorted(self.settings.log_dir.glob("*.jsonl")):
            records += [json.loads(line) for line in path.read_text().splitlines()]
        return records

    def test_scan_changes_nothing_and_logs(self) -> None:
        code, out, _ = self.run_cli("scan")
        self.assertEqual(code, 0)
        self.assertIn("ログファイル: 1 件", out)
        self.assertIn("参照されない設定ファイル: 1 件", out)
        self.assertTrue(self.old_log.exists() and self.orphan.exists())
        self.assertFalse((self.home / ".Trash").exists())
        self.assertEqual([r["event"] for r in self.logs()], ["scan", "found", "found"])

    def test_scan_json_and_category_filter(self) -> None:
        code, out, _ = self.run_cli("scan", "--json", "-c", "logs")
        self.assertEqual(code, 0)
        self.assertEqual([r["category"] for r in json.loads(out)], ["logs"])
        self.assertEqual(json.loads(out)[0]["risk"], "safe")

    def test_clean_declined_keeps_files(self) -> None:
        code, out, prompts = self.run_cli("clean", answer="n")
        self.assertEqual(code, 0)
        self.assertEqual(len(prompts), 1)
        self.assertIn("中止しました", out)
        self.assertTrue(self.old_log.exists() and self.orphan.exists())

    def test_clean_confirmed_moves_to_trash(self) -> None:
        code, _out, prompts = self.run_cli("clean", answer="y")
        self.assertEqual(code, 0)
        self.assertEqual(len(prompts), 1)
        self.assertFalse(self.old_log.exists() or self.orphan.exists())
        trash = {p.name for p in (self.home / ".Trash").iterdir()}
        self.assertEqual(trash, {"old.log", "com.gone.app.plist"})
        events = [r["event"] for r in self.logs()]
        self.assertEqual(events.count("trashed"), 2)
        self.assertEqual(events[-1], "done")

    def test_clean_yes_skips_prompt(self) -> None:
        code, _out, prompts = self.run_cli("clean", "--yes")
        self.assertEqual(code, 0)
        self.assertEqual(prompts, [])
        self.assertFalse(self.old_log.exists())

    def test_clean_without_log_aborts(self) -> None:
        # ログ置き場をファイルで塞ぎ、ログを作れない状態にする
        blocker = self.home / ".local"
        blocker.write_text("not a directory")
        code, _out, prompts = self.run_cli("clean", "--yes")
        self.assertEqual(code, 1)
        self.assertEqual(prompts, [])
        self.assertTrue(self.old_log.exists() and self.orphan.exists())

    def run_select(self, paths, *extra):
        out = io.StringIO()
        code = main(["clean", "--select-stdin", "--json", *extra], settings=self.settings,
                    out=out, use_system_trash=False, stdin=io.StringIO(json.dumps(paths)))
        return code, out.getvalue()

    def test_cli_keeps_anchor_fixed_when_home_is_redirected_after_scan(self) -> None:
        # main() を通した確認: スキャンの直後にホームが別の場所へのリンクに差し替えられても、
        # スキャン前に確定した起点を消去まで使うので、差し替え先のファイルは消さない
        other = self.root / "other-home"
        real_scan = cli_module.scan
        swapped = []

        def scan_then_redirect(*args, **kwargs):
            items = real_scan(*args, **kwargs)
            if not swapped:
                swapped.append(True)
                shutil.copytree(self.home, other, symlinks=True)
                os.rename(self.home, self.root / "home.moved")
                os.symlink(other, self.home)
            return items

        with mock.patch("maccleaner.cli.scan", side_effect=scan_then_redirect):
            code, out = self.run_select([str(self.old_log)], "--yes", "--permanent")
        self.assertEqual(code, 1)
        result = json.loads(out)
        self.assertEqual((result["moved"], result["failed"]), (0, 1))
        self.assertIn("消去できませんでした", result["errors"][0]["message"])
        self.assertTrue((other / "Library/Logs/old.log").exists())
        self.assertTrue((self.root / "home.moved/Library/Logs/old.log").exists())

    def test_cli_rechecks_identity_right_before_deleting(self) -> None:
        # main() を通した確認: 確認後の照合を終えてから消すまでの間に置き直された項目は消さない
        real_delete = cli_module.delete_many

        def swap_then_delete(paths, *args, **kwargs):
            replacement = make_file(self.old_log.with_name("replacement.tmp"), 90, b"another old log")
            os.replace(replacement, self.old_log)
            return real_delete(paths, *args, **kwargs)

        out = io.StringIO()
        with mock.patch("maccleaner.cli.delete_many", side_effect=swap_then_delete):
            code = main(["clean", "--permanent", "-c", "logs"], settings=self.settings,
                        input_fn=lambda _prompt: "y", out=out, use_system_trash=False)
        self.assertEqual(code, 1)
        self.assertEqual(self.old_log.read_bytes(), b"another old log")
        errors = [r for r in self.logs() if r.get("event") == "error"]
        self.assertTrue(any("置き換わっている" in r["message"] for r in errors))

    def test_item_without_identity_is_not_deleted(self) -> None:
        # 検出時に実体を調べられなかった項目は、照合できないので消さず、失敗として記録する
        with mock.patch("maccleaner.cli._identity", return_value=None):
            code, out = self.run_select([str(self.old_log)], "--yes", "--permanent")
        self.assertEqual(code, 1)
        result = json.loads(out)
        self.assertEqual((result["moved"], result["failed"]), (0, 1))
        self.assertIn("確認できなかった", result["errors"][0]["message"])
        self.assertTrue(self.old_log.exists())

    def test_select_stdin_moves_only_selected(self) -> None:
        code, out = self.run_select([str(self.old_log)], "--yes")
        self.assertEqual(code, 0)
        result = json.loads(out)
        self.assertEqual((result["moved"], result["failed"], result["errors"]), (1, 0, []))
        self.assertFalse(self.old_log.exists())
        self.assertTrue(self.orphan.exists())  # 選ばなかったものは残る

    def test_select_stdin_ignores_undetected_paths(self) -> None:
        # スキャンで検出されないパス（新しいログ、許可範囲外）は渡されても動かさない
        fresh = make_file(self.lib / "Logs/fresh.log", 0)
        outside = make_file(self.home / "Documents/keep.txt", 90)
        code, out = self.run_select([str(fresh), str(outside)], "--yes")
        self.assertEqual(code, 1)
        result = json.loads(out)
        self.assertEqual((result["moved"], result["failed"]), (0, 2))
        self.assertTrue(fresh.exists() and outside.exists() and self.old_log.exists())

    def test_select_stdin_requires_yes(self) -> None:
        with self.assertRaises(SystemExit):
            self.run_select([str(self.old_log)])
        self.assertTrue(self.old_log.exists())

    def test_clean_permanent_confirmed_deletes(self) -> None:
        code, out, prompts = self.run_cli("clean", "--permanent", answer="y")
        self.assertEqual(code, 0)
        self.assertIn("元に戻せません", prompts[0])
        self.assertIn("消去: 2 件", out)
        self.assertFalse(self.old_log.exists() or self.orphan.exists())
        self.assertFalse((self.home / ".Trash").exists())  # ゴミ箱には入らない
        records = self.logs()
        self.assertEqual([r["event"] for r in records].count("deleted"), 2)
        self.assertTrue(records[-1]["permanent"])

    def test_permanent_with_yes_is_rejected_without_selection(self) -> None:
        with self.assertRaises(SystemExit):
            self.run_cli("clean", "--permanent", "--yes")
        self.assertTrue(self.old_log.exists() and self.orphan.exists())

    def test_permanent_prompt_shows_risky_count(self) -> None:
        _code, _out, prompts = self.run_cli("clean", "--permanent", answer="n")
        self.assertIn("「問題なし」以外の項目が 1 件", prompts[0])  # 設定ファイルが 1 件

    def test_items_changed_while_waiting_for_confirmation_are_kept(self) -> None:
        # 確認を待つ間にログが書き換えられた（新しくなった）場合、その項目は消さない
        def answer_after_change(_prompt: str) -> str:
            make_file(self.old_log, 0, b"rewritten while waiting")
            return "y"

        out = io.StringIO()
        code = main(["clean", "--permanent"], settings=self.settings, input_fn=answer_after_change,
                    out=out, use_system_trash=False)
        self.assertEqual(code, 1)
        self.assertEqual(self.old_log.read_bytes(), b"rewritten while waiting")
        self.assertFalse(self.orphan.exists())
        self.assertIn("消去: 1 件", out.getvalue())

    def test_item_replaced_by_another_old_file_while_waiting_is_kept(self) -> None:
        # 確認を待つ間に、同じパスへ別の古いファイルが置き直された場合。再スキャンでも検出されるが、
        # 利用者が確認したものとは別物なので消さない
        def answer_after_swap(_prompt: str) -> str:
            replacement = make_file(self.old_log.with_name("replacement.tmp"), 90, b"another old log")
            os.replace(replacement, self.old_log)
            return "y"

        out = io.StringIO()
        code = main(["clean", "--permanent"], settings=self.settings, input_fn=answer_after_swap,
                    out=out, use_system_trash=False)
        self.assertEqual(code, 1)
        self.assertEqual(self.old_log.read_bytes(), b"another old log")
        self.assertFalse(self.orphan.exists())

    def test_clean_permanent_declined_keeps_files(self) -> None:
        code, out, prompts = self.run_cli("clean", "--permanent", answer="")
        self.assertEqual(code, 0)
        self.assertEqual(len(prompts), 1)
        self.assertIn("中止しました", out)
        self.assertTrue(self.old_log.exists() and self.orphan.exists())

    def test_select_stdin_permanent_deletes_only_selected(self) -> None:
        fresh = make_file(self.lib / "Logs/fresh.log", 0)
        code, out = self.run_select([str(self.old_log), str(fresh)], "--yes", "--permanent")
        self.assertEqual(code, 1)  # 検出されない fresh.log は処理しないので失敗 1 件
        result = json.loads(out)
        self.assertEqual((result["moved"], result["failed"], result["permanent"]), (1, 1, True))
        self.assertFalse(self.old_log.exists())
        self.assertTrue(fresh.exists() and self.orphan.exists())
        self.assertFalse((self.home / ".Trash").exists())

    def test_default_clean_is_not_permanent(self) -> None:
        code, out = self.run_select([str(self.old_log)], "--yes")
        self.assertEqual(code, 0)
        self.assertFalse(json.loads(out)["permanent"])
        self.assertTrue((self.home / ".Trash/old.log").exists())

    def lock_mac_folder(self) -> Path:
        """Mac 特有のファイルを探す場所に、読めないフォルダを 1 つ作る。"""
        if os.geteuid() == 0:
            self.skipTest("root ではアクセス許可の検査が効かない")
        disk = self.root / "disk"
        locked = disk / "locked"
        make_file(locked / ".DS_Store", 1)
        os.chmod(locked, 0)
        self.addCleanup(os.chmod, locked, 0o755)
        return disk

    def test_scan_json_stays_array_and_report_is_object(self) -> None:
        disk = self.lock_mac_folder()
        _code, out, _ = self.run_cli("scan", "--json", "--mac-files-in", str(disk))
        self.assertIsInstance(json.loads(out), list)
        code, out, _ = self.run_cli("scan", "--json", "--report", "--mac-files-in", str(disk))
        self.assertEqual(code, 0)
        report = json.loads(out)
        self.assertEqual({r["category"] for r in report["items"]}, {"logs", "orphans"})
        self.assertEqual(report["unreadable"],
                         [{"path": str(disk / "locked"), "message": "アクセスが許可されていません"}])
        self.assertEqual(report["unreadable_total"], 1)
        self.assertEqual(report["unreadable_in_targets"], 1)
        self.assertTrue(Path(report["log"]).is_file())

    def test_report_unreadable_in_targets_ignores_other_places(self) -> None:
        # 指定した場所と無関係な場所だけが読めない場合は 0（名前が前方一致するだけの場所も無関係）
        if os.geteuid() == 0:
            self.skipTest("root ではアクセス許可の検査が効かない")
        disk = self.root / "disk"
        make_file(disk / "photos/.DS_Store", 1)
        other = self.root / "disk2"
        other.mkdir()
        os.chmod(other, 0)
        self.addCleanup(os.chmod, other, 0o755)
        self.settings.launchd_dirs = [self.lib / "LaunchAgents", other]
        code, out, _ = self.run_cli("scan", "--json", "--report", "--mac-files-in", str(disk))
        self.assertEqual(code, 0)
        report = json.loads(out)
        self.assertEqual(report["unreadable_total"], 1)
        self.assertEqual(report["unreadable_in_targets"], 0)

    def test_report_requires_json(self) -> None:
        with self.assertRaises(SystemExit):
            self.run_cli("scan", "--report")

    def test_scan_logs_and_prints_unreadable(self) -> None:
        disk = self.lock_mac_folder()
        err = io.StringIO()
        with mock.patch("sys.stderr", err):
            code, _out, _ = self.run_cli("scan", "--mac-files-in", str(disk))
        self.assertEqual(code, 0)
        self.assertIn("読めなかった場所: 1 件", err.getvalue())
        self.assertIn(f"  {disk / 'locked'}（アクセスが許可されていません）", err.getvalue())
        unreadable = [r for r in self.logs() if r["event"] == "unreadable"]
        self.assertEqual([(r["path"], r["message"]) for r in unreadable],
                         [(str(disk / "locked"), "アクセスが許可されていません")])

    def test_unreadable_more_is_logged_over_limit(self) -> None:
        real_add = scanners.Notices.add

        def scan_with_many(settings, categories, notices=None):
            for n in range(scanners.MAX_NOTICES + 3):
                real_add(notices, f"/x/{n}", PermissionError(13, "denied"))
            return []

        with mock.patch("maccleaner.cli.scan", side_effect=scan_with_many):
            self.run_cli("scan", "--json")
        records = self.logs()
        self.assertEqual(sum(1 for r in records if r["event"] == "unreadable"), 200)
        self.assertEqual([r["count"] for r in records if r["event"] == "unreadable_more"], [3])

    def test_clean_json_has_unreadable(self) -> None:
        disk = self.lock_mac_folder()
        code, out = self.run_select([str(self.old_log)], "--yes", "--mac-files-in", str(disk))
        self.assertEqual(code, 0)
        result = json.loads(out)
        self.assertEqual(result["moved"], 1)
        self.assertEqual(result["unreadable_total"], 1)
        self.assertEqual(result["unreadable_in_targets"], 1)
        self.assertEqual(result["unreadable"][0]["path"], str(disk / "locked"))
        # 対象が 0 件で早く返す経路にも同じキーがある
        code, out = self.run_select([], "--yes")
        self.assertEqual(json.loads(out)["unreadable"], [])
        self.assertEqual(json.loads(out)["unreadable_total"], 0)
        self.assertEqual(json.loads(out)["unreadable_in_targets"], 0)
        code, out = self.run_select([], "--yes", "--mac-files-in", str(disk))
        self.assertEqual(json.loads(out)["unreadable_in_targets"], 1)

    def test_logs_json_lists_newest_first(self) -> None:
        log_dir = self.settings.log_dir
        log_dir.mkdir(parents=True)
        older = log_dir / log_name("clean", 2)
        newer = log_dir / log_name("scan", 1)
        older.write_text("{}\n")
        newer.write_text("{}\n{}\n")
        (log_dir / "notes.jsonl").write_text("x")
        (log_dir / "20261301_000000_scan_1.jsonl").write_text("x")  # 13 月は日時として成り立たない
        os.symlink(older, log_dir / log_name("scan", 0.5, pid=2))
        before = sorted(p.name for p in log_dir.iterdir())
        code, out, _ = self.run_cli("logs", "--json")
        self.assertEqual(code, 0)
        result = json.loads(out)
        self.assertEqual(result["dir"], str(log_dir))
        self.assertEqual([f["name"] for f in result["files"]], [newer.name, older.name])
        self.assertEqual([f["command"] for f in result["files"]], ["scan", "clean"])
        self.assertEqual(result["files"][0]["size"], newer.stat().st_size)
        self.assertEqual(result["files"][0]["path"], str(newer))
        self.assertEqual(result["files"][1]["time"],
                         datetime.strptime(older.name[:15], "%Y%m%d_%H%M%S").isoformat())
        # logs は新しいログを作らない
        self.assertEqual(sorted(p.name for p in log_dir.iterdir()), before)

    def test_logs_text(self) -> None:
        code, out, _ = self.run_cli("logs")
        self.assertEqual(code, 0)
        self.assertIn("実行ログはありません", out)
        self.assertFalse(self.settings.log_dir.exists())
        self.run_cli("scan")
        _code, out, _ = self.run_cli("logs")
        self.assertIn("スキャン", out)
        self.assertIn(f"保存先: {self.settings.log_dir}", out)

    def test_old_logs_are_pruned(self) -> None:
        log_dir = self.settings.log_dir
        log_dir.mkdir(parents=True)
        old_scan = log_dir / log_name("scan", 31)
        recent_scan = log_dir / log_name("scan", 29)
        old_clean = log_dir / log_name("clean", 31)
        ancient_clean = log_dir / log_name("clean", 366)
        other = log_dir / "20200101_000000_scan_x.jsonl"  # パターンに合わない
        ancient_target = self.root / log_name("scan", 400, pid=9)
        link = log_dir / log_name("scan", 400, pid=8)
        for path in (old_scan, recent_scan, old_clean, ancient_clean, other, ancient_target):
            path.write_text("{}\n")
        os.symlink(ancient_target, link)
        log = RunLog(self.settings, "scan")
        log.close()
        self.assertFalse(old_scan.exists())
        self.assertFalse(ancient_clean.exists())
        self.assertTrue(recent_scan.exists() and old_clean.exists() and other.exists())
        self.assertTrue(link.is_symlink() and ancient_target.exists())
        self.assertTrue(log.path.exists())
        self.assertEqual([entry.path for entry in list_logs(log_dir) if entry.path == log.path], [log.path])

    def test_log_name_with_trailing_newline_is_ignored(self) -> None:
        # 末尾に改行が付いた名前は RunLog のログではない。期限を過ぎていても消さず、一覧にも出さない
        log_dir = self.settings.log_dir
        log_dir.mkdir(parents=True)
        odd = log_dir / "20200101_000000_scan_1.jsonl\n"
        odd.write_text("{}\n")
        log = RunLog(self.settings, "scan")
        log.close()
        self.assertTrue(odd.exists())
        self.assertEqual([entry.path for entry in list_logs(log_dir)], [log.path])
        _code, out, _ = self.run_cli("logs", "--json")
        self.assertNotIn(odd.name, [f["name"] for f in json.loads(out)["files"]])

    def test_rejects_non_positive_days(self) -> None:
        with self.assertRaises(SystemExit):
            self.run_cli("scan", "--log-days", "0")


if __name__ == "__main__":
    unittest.main()
