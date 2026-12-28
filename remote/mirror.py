#!/usr/bin/python3
"""このマシンのフォルダを、別のマシン（接続先）の同じ場所へ同期し続ける。

接続先で動作するエージェントは、このマシンのファイルを読めない。本人が「最新のスクショ」や
「Downloads のこれ」と言ったときに接続先で読めるように、指定したフォルダを一方向に同期する。

- 接続先は REMOTE_DEV_HOST（~/.ssh/config の Host の名前）。無ければ何もしない
- 同期は一方向で、このマシンのファイルは読み取るだけ。接続先で作られたファイルは変更しない（接続先のエージェントがダウンロードしたファイルは残る）
- このマシンで削除したファイルは、このマシンから送信したままのものに限って接続先でも削除する。送信したファイルは、サイズと更新時刻を
  添えて SENT に記録する（接続先で同じ名前で作り直されたファイルや、書き換えられたファイルは削除しない）
- 同じ名前のファイルが両方にあれば、このマシンのファイルで上書きする（接続先で、届いたファイルを直接書き換えると変更が失われる）
- フォルダの直下が変わったらすぐ同期し、サブフォルダの中の変更を反映するために FULL_SECONDS おきに全体を同期する
- 同時に動作するのは 1 つだけ。既に動作していれば、すぐ終了する
"""

import fcntl
import fnmatch
import json
import os
import shlex
import subprocess
import sys
import threading
import time
import unicodedata

HOME = os.path.expanduser("~")
# ホームディレクトリからの相対パス。接続先でも同じ場所に同期する
FOLDERS = ("Pictures/Screenshots", "Downloads")
# 書き込み途中のファイルと、OS が作成するファイル
EXCLUDES = (".DS_Store", ".localized", "*.crdownload", "*.download", "*.part")
INTERVAL = 3
FULL_SECONDS = 300
TIMEOUT = 3600  # 最初の 1 回は全体を送信する
PARTIAL = (23, 24)  # rsync が一部のファイルを送信できなかった（読み取れない、送信前に消えた）ときの終了コード
LOCK = os.path.join(HOME, ".cache", "remote-mirror.lock")
SENT = os.path.join(HOME, ".cache", "remote-mirror")  # 送信したファイルの一覧をフォルダごとに保存する場所
# 再利用している接続が切れていたら（スリープ、回線の切り替え）、45 秒で検出して再接続する
SSH = ("ssh -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ControlMaster=auto "
       "-o ControlPath=~/.cache/remote-mirror-%C.sock -o ControlPersist=60")


def signature(path):
    """フォルダの直下が変わると変化する値を返す。フォルダが無ければ None。"""
    try:
        with os.scandir(path) as entries:
            return tuple(sorted((e.name, e.stat(follow_symlinks=False).st_mtime_ns) for e in entries))
    except OSError:
        return None


def listing(path):
    """フォルダの中のファイルとフォルダを、{フォルダからの相対パス: [サイズ, 更新時刻（秒）]} で返す。

    フォルダの値は [None, None]。同期の対象外のものは含めない。読み取れない場所があれば None を返す（ファイルが消えた場合と区別できないため）。
    """
    found, blind = {}, []
    for base, folders, files in os.walk(path, onerror=blind.append):
        for name in folders + files:
            if any(fnmatch.fnmatch(name, pattern) for pattern in EXCLUDES):
                continue
            full = os.path.join(base, name)
            try:
                info = os.lstat(full)
            except OSError:
                continue  # 走査中に消えた
            plain = name in files and not os.path.islink(full)
            found[os.path.relpath(full, path)] = [info.st_size, int(info.st_mtime)] if plain else [None, None]
    return None if blind else found


def same(name):
    """接続先のファイルシステムが同じファイルと見なす名前を、同じ値に変換する。"""
    return unicodedata.normalize("NFC", name).casefold()


def sent_file(host, folder):
    # 接続先ごとに分ける。接続先を変更したときに、その接続先へ送信していないファイルを削除しないようにする
    return os.path.join(SENT, host.replace("/", "-"), folder.replace("/", "-") + ".json")


def recall(host, folder):
    """前回の同期の時点で送信済みのファイルとフォルダの表（listing と同じ形）を返す。記録が無ければ空。"""
    try:
        with open(sent_file(host, folder)) as source:
            found = json.load(source)
        return found if isinstance(found, dict) else {}
    except (OSError, ValueError):
        return {}


def remember(host, folder, sent):
    target = sent_file(host, folder)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    scratch = target + ".new"
    with open(scratch, "w") as out:
        json.dump(sent, out, ensure_ascii=False, sort_keys=True)
    os.replace(scratch, target)


# 接続先で実行するスクリプト。標準入力の [名前, サイズ, 更新時刻] のうち、送信したときのままのファイルと、空のフォルダだけを削除する。
# フォルダの外（.. や絶対パス、リンクをたどった先）は変更しない
REMOVER = """
import json, os, sys
root = os.path.realpath(os.path.join(os.path.expanduser('~'), sys.argv[1]))
os.chdir(root)
for name, size, mtime in json.load(sys.stdin):
    if not name or name.startswith('/') or '..' in name.split('/'):
        continue
    if os.path.commonpath([root, os.path.realpath(os.path.dirname(os.path.join(root, name)))]) != root:
        continue
    try:
        info = os.lstat(name)
        if size is None:
            if os.path.isdir(name) and not os.path.islink(name):
                os.rmdir(name)
        elif os.path.isfile(name) and not os.path.islink(name) and [info.st_size, int(info.st_mtime)] == [size, mtime]:
            os.remove(name)
    except OSError:
        pass
"""


def remove_far(host, folder, gone):
    """接続先の folder から、gone（listing と同じ形）のうち、送信したときのままのものを削除する。成功したら True。"""
    # 階層の深いものを先に並べる。ファイルを先に削除し、ファイルが残っているフォルダは削除されずに残る
    ordered = [[name, *gone[name]] for name in sorted(gone, key=lambda name: (-name.count("/"), name))]
    command = SSH.split() + [host, "/usr/bin/python3", "-c", shlex.quote(REMOVER), shlex.quote(folder)]
    try:
        return subprocess.run(command, input=json.dumps(ordered).encode(), stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=120).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def mirror(host, folder):
    """1 つのフォルダを同期する。成功したら True。"""
    source = os.path.join(HOME, folder)
    now = listing(source)
    command = ["rsync", "-a", "-e", SSH]
    for pattern in EXCLUDES:
        command += ["--exclude", pattern]
    command += [source + "/", f"{host}:{folder}/"]
    try:
        # 読み取れないファイルがあるだけ（PARTIAL）なら、送信できた分は届いている。これを失敗として扱うと、数秒おきに全体を
        # 再送信し続け、このマシンで削除したファイルも接続先に残り続ける
        if subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, timeout=TIMEOUT).returncode not in (0, *PARTIAL):
            return False
    except (OSError, subprocess.SubprocessError):
        return False
    if now is None:
        return True  # 読み取れない場所がある。今回は送信だけにして、削除と記録は、全体を読み取れた回に任せる
    # 大文字と小文字だけを変えた名前は、接続先では同じファイルを指す。古い名前で削除すると、送信したばかりのファイルが消える
    # 濁点の表現（NFC と NFD）だけが違う名前も同じ
    kept = {same(name) for name in now}
    gone = {name: mark for name, mark in recall(host, folder).items() if same(name) not in kept}
    if gone and not remove_far(host, folder, gone):
        return False
    remember(host, folder, now)
    return True


def step(state, host, now, folders=FOLDERS):
    """変更があったフォルダと、長く同期していないフォルダを同期する。state は、フォルダごとの (同期したときの値, 時刻)。"""
    for folder in folders:
        current = signature(os.path.join(HOME, folder))
        if current is None:
            continue
        seen, at = state.get(folder, (None, None))
        if current == seen and now - at < FULL_SECONDS:
            continue
        if mirror(host, folder):
            state[folder] = (current, now)
        else:
            state.pop(folder, None)


def watch(host, folder):
    """1 つのフォルダを監視し続ける。"""
    state = {}
    while True:
        try:
            step(state, host, time.monotonic(), (folder,))
        except Exception:  # 1 回の失敗（ディスクが一杯など）で、このフォルダの監視を終了させない
            state.clear()
        time.sleep(INTERVAL)


def main():
    host = os.environ.get("REMOTE_DEV_HOST")
    if not host:
        return 0
    os.makedirs(os.path.dirname(LOCK), exist_ok=True)
    lock = open(LOCK, "a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return 0
    # フォルダごとに別々のスレッドで監視する。大きなダウンロードを送信しているあいだも、スクリーンショットはすぐ届く
    watchers = [threading.Thread(target=watch, args=(host, folder), daemon=True) for folder in FOLDERS]
    for watcher in watchers:
        watcher.start()
    for watcher in watchers:
        watcher.join()
    return 0


if __name__ == "__main__":
    sys.exit(main())
