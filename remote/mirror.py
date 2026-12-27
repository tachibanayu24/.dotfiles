#!/usr/bin/python3
"""このマシンのフォルダを、別のマシンの同じ場所へ写し続ける。

別のマシンで動くエージェントは、このマシンのファイルを読めない。本人が「最新のスクショ」や
「Downloads のこれ」と言ったときに向こうで読めるように、決めたフォルダを一方向に写す。

- 接続先は REMOTE_DEV_HOST（~/.ssh/config の Host の名前）。無ければ何もしない
- 一方向で、こちらのファイルは読むだけ。向こうで作られたファイルには触らない（向こうのエージェントが落としたものが残る）
- こちらで消したファイルは、こちらから送ったものに限って向こうでも消す。送ったものは SENT に覚えておく
- 同じ名前のファイルが両方にあれば、こちらのもので上書きする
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

HOME = os.path.expanduser("~")
# 家の下からの場所。向こうでも同じ場所に置く
FOLDERS = ("Pictures/Screenshots", "Downloads")
# 書いている途中のファイルと、OS が置くファイル
EXCLUDES = (".DS_Store", ".localized", "*.crdownload", "*.download", "*.part")
INTERVAL = 3
FULL_SECONDS = 300
TIMEOUT = 3600  # 最初の 1 回は全部を送る
LOCK = os.path.join(HOME, ".cache", "remote-mirror.lock")
SENT = os.path.join(HOME, ".cache", "remote-mirror")  # フォルダごとの、送ったものの一覧
SSH = ("ssh -o BatchMode=yes -o ConnectTimeout=5 -o ControlMaster=auto "
       "-o ControlPath=~/.cache/remote-mirror-%C.sock -o ControlPersist=60")


def signature(path):
    """直下の変更で変わる値。フォルダが無ければ None。"""
    try:
        with os.scandir(path) as entries:
            return tuple(sorted((e.name, e.stat(follow_symlinks=False).st_mtime_ns) for e in entries))
    except OSError:
        return None


def listing(path):
    """フォルダの中のファイルとフォルダ。フォルダからの場所で返す。写さないものは入れない。"""
    found = set()
    for base, folders, files in os.walk(path):
        for name in folders + files:
            if not any(fnmatch.fnmatch(name, pattern) for pattern in EXCLUDES):
                found.add(os.path.relpath(os.path.join(base, name), path))
    return found


def sent_file(folder):
    return os.path.join(SENT, folder.replace("/", "-") + ".json")


def recall(folder):
    """前に送ったものの一覧。覚えが無ければ空。"""
    try:
        with open(sent_file(folder)) as source:
            return set(json.load(source))
    except (OSError, ValueError, TypeError):
        return set()


def remember(folder, names):
    os.makedirs(SENT, exist_ok=True)
    scratch = sent_file(folder) + ".new"
    with open(scratch, "w") as out:
        json.dump(sorted(names), out, ensure_ascii=False)
    os.replace(scratch, sent_file(folder))


def remove_far(host, folder, names):
    """向こうの folder から、names だけを消す。フォルダは、空になっていれば消す。通ったら True。"""
    # 深いものを先に並べる。ファイルは消え、中身の残っているフォルダは消えずに残る
    ordered = sorted(names, key=lambda name: (-name.count("/"), name))
    script = ("import os,sys\n"
              "os.chdir(os.path.join(os.path.expanduser('~'), sys.argv[1]))\n"
              "for n in sys.stdin.buffer.read().split(b'\\0'):\n"
              "    n = os.fsdecode(n)\n"
              "    if not n or n.startswith('/') or '..' in n.split('/'):\n"
              "        continue\n"
              "    try:\n"
              "        os.rmdir(n) if os.path.isdir(n) and not os.path.islink(n) else os.remove(n)\n"
              "    except OSError:\n"
              "        pass\n")
    command = SSH.split() + [host, "/usr/bin/python3", "-c", shlex.quote(script), shlex.quote(folder)]
    try:
        return subprocess.run(command, input="\0".join(ordered).encode(), stdout=subprocess.DEVNULL,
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
        if subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, timeout=TIMEOUT).returncode != 0:
            return False
    except (OSError, subprocess.SubprocessError):
        return False
    gone = recall(folder) - now
    if gone and not remove_far(host, folder, gone):
        return False
    remember(folder, now)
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
        step(state, host, time.monotonic(), (folder,))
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
