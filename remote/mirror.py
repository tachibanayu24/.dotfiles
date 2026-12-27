#!/usr/bin/python3
"""このマシンのフォルダを、別のマシンの同じ場所へ写し続ける。

別のマシンで動くエージェントは、このマシンのファイルを読めない。本人が「最新のスクショ」や
「Downloads のこれ」と言ったときに向こうで読めるように、決めたフォルダを一方向に写す。

- 接続先は REMOTE_DEV_HOST（~/.ssh/config の Host の名前）。無ければ何もしない
- 向こうは写しで、こちらに無いファイルは消す。向こうで書いたものは残らない
- フォルダの直下が変わったらすぐ写し、奥の変更を拾うために FULL_SECONDS おきに全部を写す
- 1 つだけ動く。もう動いていれば、すぐ終わる
"""

import fcntl
import os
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
SSH = ("ssh -o BatchMode=yes -o ConnectTimeout=5 -o ControlMaster=auto "
       "-o ControlPath=~/.cache/remote-mirror-%C.sock -o ControlPersist=60")


def signature(path):
    """直下の変更で変わる値。フォルダが無ければ None。"""
    try:
        with os.scandir(path) as entries:
            return tuple(sorted((e.name, e.stat(follow_symlinks=False).st_mtime_ns) for e in entries))
    except OSError:
        return None


def mirror(host, folder):
    """1 つのフォルダを写す。通ったら True。"""
    command = ["rsync", "-a", "--delete", "-e", SSH]
    for pattern in EXCLUDES:
        command += ["--exclude", pattern]
    command += [os.path.join(HOME, folder) + "/", f"{host}:{folder}/"]
    try:
        return subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=TIMEOUT).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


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
