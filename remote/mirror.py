#!/usr/bin/python3
"""このマシンのフォルダを、別のマシンの同じ場所へ写し続ける。

別のマシンで動くエージェントは、このマシンのファイルを読めない。本人が「最新のスクショ」や
「Downloads のこれ」と言ったときに向こうで読めるように、決めたフォルダを一方向に写す。

- 接続先は REMOTE_DEV_HOST（~/.ssh/config の Host の名前）。無ければ何もしない
- 一方向で、こちらのファイルは読むだけ。向こうで作られたファイルには触らない（向こうのエージェントが落としたものが残る）
- こちらで消したファイルは、こちらから送ったままのものに限って向こうでも消す。送ったものは、大きさと時刻を
  添えて SENT に覚えておく（向こうで同じ名前のまま作り直されたもの、書き換えられたものは消さない）
- 同じ名前のファイルが両方にあれば、こちらのもので上書きする（向こうで届いたファイルを直接書き換えると失われる）
- フォルダの直下が変わったらすぐ写し、奥の変更を拾うために FULL_SECONDS おきに全部を写す
- 1 つだけ動く。もう動いていれば、すぐ終わる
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
# 家の下からの場所。向こうでも同じ場所に置く
FOLDERS = ("Pictures/Screenshots", "Downloads")
# 書いている途中のファイルと、OS が置くファイル
EXCLUDES = (".DS_Store", ".localized", "*.crdownload", "*.download", "*.part")
INTERVAL = 3
FULL_SECONDS = 300
TIMEOUT = 3600  # 最初の 1 回は全部を送る
PARTIAL = (23, 24)  # rsync が、一部を送れなかった（読めない、送る前に消えた）ときの終了コード
LOCK = os.path.join(HOME, ".cache", "remote-mirror.lock")
SENT = os.path.join(HOME, ".cache", "remote-mirror")  # フォルダごとの、送ったものの一覧
# 使い回している接続が切れていたら（スリープ、回線の切り替え）、45 秒で気づいてつなぎ直す
SSH = ("ssh -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ControlMaster=auto "
       "-o ControlPath=~/.cache/remote-mirror-%C.sock -o ControlPersist=60")


def signature(path):
    """直下の変更で変わる値。フォルダが無ければ None。"""
    try:
        with os.scandir(path) as entries:
            return tuple(sorted((e.name, e.stat(follow_symlinks=False).st_mtime_ns) for e in entries))
    except OSError:
        return None


def listing(path):
    """フォルダの中のファイルとフォルダ。フォルダからの場所から、[大きさ, 更新時刻（秒）] を引く表で返す。

    フォルダは [None, None]。写さないものは入れない。読めない場所があったら None（中身が消えたのと見分けられない）。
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
                continue  # 数えているあいだに消えた
            plain = name in files and not os.path.islink(full)
            found[os.path.relpath(full, path)] = [info.st_size, int(info.st_mtime)] if plain else [None, None]
    return None if blind else found


def same(name):
    """向こうのファイルシステムが同じファイルと見なす名前を、同じ値にする。"""
    return unicodedata.normalize("NFC", name).casefold()


def sent_file(host, folder):
    # 接続先ごとに分ける。接続先を替えたときに、そこへ送っていないものを消さない
    return os.path.join(SENT, host.replace("/", "-"), folder.replace("/", "-") + ".json")


def recall(host, folder):
    """前に送ったものの表（listing と同じ形）。覚えが無ければ空。"""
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


# 向こうで流す。標準入力の [名前, 大きさ, 更新時刻] のうち、送ったときのままのファイルと、空のフォルダだけを消す。
# フォルダの外（.. や絶対の場所、リンクをたどった先）には触らない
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
    """向こうの folder から、gone（listing と同じ形）のうち、送ったときのままのものを消す。通ったら True。"""
    # 深いものを先に並べる。ファイルは消え、中身の残っているフォルダは消えずに残る
    ordered = [[name, *gone[name]] for name in sorted(gone, key=lambda name: (-name.count("/"), name))]
    command = SSH.split() + [host, "/usr/bin/python3", "-c", shlex.quote(REMOVER), shlex.quote(folder)]
    try:
        return subprocess.run(command, input=json.dumps(ordered).encode(), stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=120).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def mirror(host, folder):
    """1 つのフォルダを写す。通ったら True。"""
    source = os.path.join(HOME, folder)
    now = listing(source)
    command = ["rsync", "-a", "-e", SSH]
    for pattern in EXCLUDES:
        command += ["--exclude", pattern]
    command += [source + "/", f"{host}:{folder}/"]
    try:
        # 読めないファイルが 1 つあるだけ（PARTIAL）なら、送れた分は届いている。そこで止めると、数秒おきに全部を
        # 送り直し続け、こちらで消したものも向こうに残り続ける
        if subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, timeout=TIMEOUT).returncode not in (0, *PARTIAL):
            return False
    except (OSError, subprocess.SubprocessError):
        return False
    if now is None:
        return True  # 読めない場所がある。写すだけにして、消すのと覚えるのは、全部を読めた回に任せる
    # 大文字と小文字だけを変えた名前は、向こうでは同じファイルを指す。古い名前で消すと、送ったばかりのものが消える
    # 濁点の表し方（NFC と NFD）だけが違う名前も同じ
    kept = {same(name) for name in now}
    gone = {name: mark for name, mark in recall(host, folder).items() if same(name) not in kept}
    if gone and not remove_far(host, folder, gone):
        return False
    remember(host, folder, now)
    return True


def step(state, host, now, folders=FOLDERS):
    """変わったフォルダと、長く写していないフォルダを写す。state は、フォルダごとの (写したときの値, 時刻)。"""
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
    """1 つのフォルダを見張り続ける。"""
    state = {}
    while True:
        try:
            step(state, host, time.monotonic(), (folder,))
        except Exception:  # 1 回の失敗（ディスクが一杯など）で、このフォルダの見張りを終わらせない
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
    # フォルダごとに別々に見張る。大きなダウンロードを送っているあいだも、スクショはすぐ届く
    watchers = [threading.Thread(target=watch, args=(host, folder), daemon=True) for folder in FOLDERS]
    for watcher in watchers:
        watcher.start()
    for watcher in watchers:
        watcher.join()
    return 0


if __name__ == "__main__":
    sys.exit(main())
