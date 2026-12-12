"""ゴミ箱への移動と、利用者が明示的に選んだ場合の完全な消去。

どちらも同じ検査（ensure_allowed）を通ったパスだけを対象にする。
"""

from __future__ import annotations

import os
import shutil
import stat
import subprocess
from pathlib import Path

from .config import Settings, is_inside_mac_skipped, is_mac_file_content, is_mac_file_name

SYSTEM_TRASH = Path("/usr/bin/trash")  # macOS 14 以降に付属


class TrashError(Exception):
    pass


def ensure_allowed(path: Path, settings: Settings) -> None:
    """path が削除を認めた場所の配下にあることを確かめる（最後の安全弁）。

    親ディレクトリのシンボリックリンクを解決したうえで比較し、リンク経由で
    許可範囲の外へ出ることを防ぐ。許可された場所そのものも移動させない。
    """
    _resolve_under_root(path, settings)


def _resolve_under_root(path: Path, settings: Settings) -> tuple[Path, tuple[str, ...]]:
    """path を含む許可された場所（実体のパス）と、そこからの相対的な要素を返す。

    どの許可された場所の配下でもなければ TrashError。
    """
    if not path.is_absolute():
        raise TrashError(f"絶対パスではありません: {path}")
    real = Path(os.path.realpath(path.parent)) / path.name
    for root in settings.allowed_roots():
        real_root = Path(os.path.realpath(root))
        if real != real_root and real_root in real.parents:
            return real_root, real.relative_to(real_root).parts
    # 利用者が指定した場所では、Mac 特有のファイルの名前を持つものだけを認める
    if is_mac_file_name(path.name):
        for target in settings.mac_targets:
            real_target = Path(os.path.realpath(target))
            if real_target in real.parents:
                return real_target, real.relative_to(real_target).parts
    raise TrashError(f"許可された場所の外にあるため処理しません: {path}")


def _under_fixed_root(path: Path, settings: Settings) -> bool:
    """path が、もとから認めている場所（~/Library の決まったフォルダと一時フォルダ）の配下か。

    False なら、利用者が指定した場所の Mac 特有のファイルとしてだけ認められている。
    """
    real = Path(os.path.realpath(path.parent)) / path.name
    return any(Path(os.path.realpath(root)) in real.parents for root in settings.allowed_roots())


def _require_mac_file(path: Path, mode: int, head: bytes) -> None:
    """利用者が指定した場所で扱うのは、Mac 特有のファイルと確かめられた通常のファイルだけ。

    フォルダやリンクは扱わない。._ で始まる名前でも、中身が AppleDouble 形式でなければ扱わない。
    中へ入らないと決めた場所（.git やアプリの中など）にあるものも扱わない。
    """
    if not stat.S_ISREG(mode):
        raise TrashError(f"通常のファイルではないため処理しません: {path}")
    if not is_mac_file_content(path.name, head):
        raise TrashError(f"Mac 特有のファイルと確認できないため処理しません: {path}")
    if is_inside_mac_skipped(path.parent):
        raise TrashError(f"対象外の場所にあるため処理しません: {path}")


def _head(path: Path) -> bytes:
    """リンクをたどらずに開き、先頭 4 バイトを読む。読めなければ空。"""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        return b""
    try:
        return os.read(fd, 4)
    except OSError:
        return b""
    finally:
        os.close(fd)


def _unique_destination(trash_dir: Path, name: str) -> Path:
    dest = trash_dir / name
    counter = 1
    while os.path.lexists(dest):
        stem, suffix = os.path.splitext(name)
        dest = trash_dir / f"{stem} {counter}{suffix}"
        counter += 1
    return dest


_BATCH = 100  # trash コマンド 1 回に渡す件数（件数が多いときの起動回数を抑える）


def _move_direct(path: Path, settings: Settings) -> str:
    """~/.Trash へ直接移動する（同名があれば連番を付け、上書きしない）。"""
    trash_dir = settings.trash_dir
    try:
        trash_dir.mkdir(mode=0o700, exist_ok=True)
        dest = _unique_destination(trash_dir, path.name)
        shutil.move(str(path), str(dest))
    except OSError as exc:
        raise TrashError(f"ゴミ箱へ移動できませんでした: {path} ({exc})") from exc
    return f"moved:{dest}"


def _check(path: Path, settings: Settings) -> None:
    ensure_allowed(path, settings)
    try:
        mode = os.lstat(path).st_mode
    except OSError:
        raise TrashError(f"すでに存在しません: {path}")
    if settings.is_excluded(path):
        raise TrashError(f"除外に指定された場所のため処理しません: {path}")
    if not _under_fixed_root(path, settings):
        # 先頭を読むのは ._ で始まるファイルだけ（.DS_Store は名前で認めるので、読めなくてもよい）
        needs_head = stat.S_ISREG(mode) and path.name != ".DS_Store"
        _require_mac_file(path, mode, _head(path) if needs_head else b"")


def move_many(paths: list[Path], settings: Settings,
              use_system_trash: bool = True) -> list[tuple[Path, str | None, str | None]]:
    """paths をゴミ箱へ移し、(パス, 方法, エラー) を入力順に返す。

    付属の trash コマンド（Finder と同じ扱いになる）があればまとめて渡し、
    成否は「元の場所から消えたか」で 1 件ずつ確かめる。なければ ~/.Trash へ直接移す。
    """
    results: dict[Path, tuple[str | None, str | None]] = {}
    valid: list[Path] = []
    for path in paths:
        try:
            _check(path, settings)
            valid.append(path)
        except TrashError as exc:
            results[path] = (None, str(exc))

    if use_system_trash and SYSTEM_TRASH.exists():
        for start in range(0, len(valid), _BATCH):
            chunk = valid[start:start + _BATCH]
            detail = ""
            try:
                # 渡すのは検査済みの絶対パスだけなので、オプションと取り違えられることはない
                # （trash コマンドは "--" を区切りとして扱わず、ファイル名とみなす）
                subprocess.run([str(SYSTEM_TRASH), *map(str, chunk)],
                               capture_output=True, text=True, timeout=600)
            except (OSError, subprocess.SubprocessError) as exc:
                detail = f"({exc})"
            for path in chunk:
                if os.path.lexists(path):
                    results[path] = (None, f"ゴミ箱へ移動できませんでした: {path} {detail}".rstrip())
                else:
                    results[path] = ("trash", None)
    else:
        for path in valid:
            try:
                results[path] = (_move_direct(path, settings), None)
            except TrashError as exc:
                results[path] = (None, str(exc))
    return [(path, *results[path]) for path in paths]


def resolve_anchors(settings: Settings) -> dict[Path, Path]:
    """消去の起点（ホームと一時フォルダ）と、その実体パスの対応を返す。

    スキャンの前に 1 回だけ呼び、その結果を消去まで使い回す。消去のたびに解決し直すと、
    スキャンの後で起点のリンク先が変えられたときに、別の場所を起点にしてしまうため。
    """
    anchors = [settings.home]
    if settings.tmp_dir is not None:
        anchors.append(Path(settings.tmp_dir))
    # 利用者が指定した場所（Mac 特有のファイルを探す場所）も、それ自体を起点にする
    anchors.extend(Path(target) for target in settings.mac_targets)
    return {anchor: Path(os.path.realpath(anchor)) for anchor in anchors}


def _locate(path: Path, settings: Settings,
            anchors: dict[Path, Path]) -> tuple[Path, tuple[str, ...]]:
    """消去のために、path を「起点の実体パス」と「起点からの要素の並び」に分ける。

    起点はホームか一時フォルダ。起点だけはリンクを解決する（/var → /private/var のように
    システムが用意したリンクがあるため）。起点より下、つまり ~/Library/Caches のような
    許可された場所そのものは解決しない。許可された場所がリンクに差し替えられていた場合に、
    リンク先を許可された場所として扱わないため。
    """
    if not path.is_absolute() or ".." in path.parts:
        raise TrashError(f"絶対パスではありません: {path}")
    roots = settings.allowed_roots()
    if is_mac_file_name(path.name):
        roots = roots + [Path(target) for target in settings.mac_targets]
    for root in roots:
        for anchor, real_anchor in anchors.items():
            if root != anchor and anchor not in root.parents:
                continue
            root_parts = root.relative_to(anchor).parts
            # path は、起点を解決する前・後のどちらの書き方でも受け付ける
            for base in (anchor, real_anchor):
                lexical_root = base.joinpath(*root_parts)
                if lexical_root in path.parents:
                    return real_anchor, root_parts + path.relative_to(lexical_root).parts
    raise TrashError(f"許可された場所の外にあるため処理しません: {path}")


# ディレクトリだけを、シンボリックリンクをたどらずに開く
_DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


def _remove_tree(name: str, parent_fd: int) -> None:
    """parent_fd のフォルダにあるフォルダ name を、中身ごと消す。リンクはたどらない。

    shutil.rmtree の dir_fd 引数は Python 3.11 以降にしかないため、自前で行う。
    階層ごとにフォルダを 1 つ開いたままにするので、極端に深い階層は開ける数の上限で
    失敗する（その場合は消し残しをエラーとして報告する）。
    """
    fd = os.open(name, _DIR_FLAGS, dir_fd=parent_fd)
    try:
        for entry in os.listdir(fd):
            if stat.S_ISDIR(os.stat(entry, dir_fd=fd, follow_symlinks=False).st_mode):
                _remove_tree(entry, fd)
            else:
                os.unlink(entry, dir_fd=fd)
    finally:
        os.close(fd)
    os.rmdir(name, dir_fd=parent_fd)


def _delete(path: Path, settings: Settings, anchors: dict[Path, Path],
            identity: tuple[int, int] | None) -> None:
    """path を完全に消去する。シンボリックリンクはリンク自体だけを消し、先はたどらない。

    検査してから消すまでの間に、途中のフォルダがリンクへ差し替えられると、パスの文字列で
    消す方法では許可範囲の外を消してしまう。これを防ぐため、"/" を起点に
    1 階層ずつ「リンクをたどらずに」開いていき、最後は開いたフォルダを基準に消す。
    途中（許可された場所そのものや、その上位を含む）にリンクがあれば開けずに失敗する。

    identity（確認した時点のデバイス番号と inode 番号）があれば、消す直前に、開いたフォルダを
    基準に比べ直す。同じパスに別のものが置き直されていたら消さない。
    """
    real_anchor, parts = _locate(path, settings, anchors)
    fd = -1
    try:
        # O_NOFOLLOW は最後の要素にしか効かないため、"/" から 1 要素ずつ開く
        fd = os.open("/", _DIR_FLAGS)
        for name in real_anchor.parts[1:] + parts[:-1]:
            next_fd = os.open(name, _DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = next_fd
        name = parts[-1]
        # follow_symlinks=False なので、ディレクトリを指すリンクはディレクトリとは判定されない
        info = os.stat(name, dir_fd=fd, follow_symlinks=False)
        if identity is not None and (info.st_dev, info.st_ino) != identity:
            raise TrashError(f"確認した時と別のものに置き換わっているため、消去しませんでした: {path}")
        if not _under_fixed_root(path, settings):
            # 開いたフォルダを基準に中身を確かめ直す（検査の後で別のファイルに置き換えられていないか）
            head = b""
            if stat.S_ISREG(info.st_mode) and name != ".DS_Store":
                file_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=fd)
                try:
                    head = os.read(file_fd, 4)
                finally:
                    os.close(file_fd)
            _require_mac_file(path, info.st_mode, head)
        if stat.S_ISDIR(info.st_mode):
            _remove_tree(name, fd)
        else:
            os.unlink(name, dir_fd=fd)
    except (OSError, NotImplementedError) as exc:
        raise TrashError(f"消去できませんでした: {path} ({exc})") from exc
    finally:
        if fd >= 0:
            os.close(fd)


def delete_many(paths: list[Path], settings: Settings,
                anchors: dict[Path, Path] | None = None,
                identities: dict[Path, tuple[int, int]] | None = None,
                ) -> list[tuple[Path, str | None, str | None]]:
    """paths を完全に消去し、(パス, 方法, エラー) を入力順に返す。元には戻せない。

    ゴミ箱への移動と同じ検査を 1 件ずつ、消す直前に行う。途中で失敗した項目は
    エラーとして返し、残りの項目の処理は続ける。
    """
    if anchors is None:
        anchors = resolve_anchors(settings)
    results: list[tuple[Path, str | None, str | None]] = []
    for path in paths:
        try:
            _check(path, settings)
            if identities is not None and path not in identities:
                # 照合を求められているのに控えがない（検出時に実体を調べられなかった）項目は消さない
                raise TrashError(f"検出した時の状態を確認できなかったため、消去しませんでした: {path}")
            _delete(path, settings, anchors, (identities or {}).get(path))
        except TrashError as exc:
            results.append((path, None, str(exc)))
        else:
            results.append((path, "deleted", None))
    return results


def move_to_trash(path: Path, settings: Settings, use_system_trash: bool = True) -> str:
    """path を 1 件ゴミ箱へ移し、使った方法の説明を返す。失敗時は TrashError。"""
    _check(path, settings)
    (_path, method, error), = move_many([path], settings, use_system_trash)
    if error is not None:
        raise TrashError(error)
    return method or ""
