#!/usr/bin/env python3
"""機械の状態（バッテリー、CPU、メモリ、通信量）を数秒おきに集めて、cmux のサイドバー（sidebars/fleet.js）へ渡す。

カスタムサイドバーは、ファイルもコマンドも読めない。受け取れるのは cmux が渡すワークスペースの情報だけなので、
グループのアンカー（見出しの裏にあって、行としては出ないワークスペース）の説明文に `@sys {JSON}` を書いて渡す。
人が書いた説明文は上書きしない。

通信量は、OS が数えている送受信のバイト数の差分から出す。計測のための通信はしない。

cmux は、自分の中で起動したプロセスからの接続しか受けない。そのため launchd からは動かせず、cmux の中で開いた
シェル（.zshrc）が起こす。同時に動くのは 1 つだけで、2 つ目はすぐ終わる。cmux に届かなくなったら終わり、
次に開いたシェルが起こし直す。
"""

import fcntl
import json
import os
import re
import shutil
import subprocess
import time

MARK = "@sys "
INTERVAL = 5  # 集めて書く間隔（秒）
RESOLVE_SECONDS = 60  # 書き先を探し直す間隔
GIVE_UP = 6  # cmux に続けてこの回数届かなければ終わる（cmux が終わったか、起動し直された）
LOCK = os.path.expanduser("~/.cache/cmux-sidebar-feed.lock")
CMUX = shutil.which("cmux") or "/Applications/cmux.app/Contents/Resources/bin/cmux"


def sh(*cmd):
    try:
        done = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return done.stdout if done.returncode == 0 else ""


def battery():
    """残量と、給電中かどうか。バッテリーの無い機械では None。"""
    out = sh("pmset", "-g", "batt")
    found = re.search(r"(\d+)%", out)
    return {"pct": int(found.group(1)), "ac": "AC Power" in out} if found else None


def memory(total):
    """使っている割合。アクティビティモニタの「使用済みメモリ」と同じ数え方（アプリ、固定、圧縮）。"""
    stat = sh("vm_stat")
    page = re.search(r"page size of (\d+)", stat)
    pages = {name.strip(): int(count) for name, count in re.findall(r"^(.+?):\s+(\d+)\.", stat, re.M)}
    try:
        used = pages["Anonymous pages"] - pages["Pages purgeable"] + pages["Pages wired down"] + pages["Pages occupied by compressor"]
    except KeyError:
        return None
    if not page or not total:
        return None
    return {"pct": round(used * int(page.group(1)) / total * 100)}


def cpu(cores):
    """全プロセスの使用率の合計を、コア数で割った概算。"""
    shares = sh("ps", "-A", "-o", "%cpu=").split()
    return {"pct": min(100, round(sum(float(x) for x in shares) / cores))} if shares and cores else None


def counters():
    """既定の経路のインターフェースと、その受信、送信の累計バイト数。"""
    route = re.search(r"interface: (\S+)", sh("route", "-n", "get", "default"))
    if not route:
        return None
    for line in sh("netstat", "-ibn", "-I", route.group(1)).splitlines():
        fields = line.split()
        if len(fields) >= 10 and fields[2].startswith("<Link"):
            return route.group(1), int(fields[6]), int(fields[9])
    return None


def carrier():
    """cmux に届いたかどうかと、書き先のアンカー。説明文が空か、前に自分が書いたものだけを選ぶ。無ければ None。"""
    try:
        groups = json.loads(sh(CMUX, "workspace-group", "list", "--json"))["groups"]
        spaces = json.loads(sh(CMUX, "workspace", "list", "--json"))["workspaces"]
    except (ValueError, KeyError):
        return False, None
    notes = {space["ref"]: space.get("description") or "" for space in spaces}
    for group in groups:
        ref = group.get("anchor_workspace_ref")
        if ref in notes and (not notes[ref] or notes[ref].startswith(MARK)):
            return True, ref
    return True, None


def main():
    os.makedirs(os.path.dirname(LOCK), exist_ok=True)
    lock = open(LOCK, "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return  # もう動いている

    cores = int(sh("sysctl", "-n", "hw.ncpu") or 0)
    total = int(sh("sysctl", "-n", "hw.memsize") or 0)
    target, resolved_at, misses = None, 0.0, 0
    before, before_at = counters(), time.time()
    while True:
        time.sleep(INTERVAL)
        after, at = counters(), time.time()
        net = None
        if after and before and after[0] == before[0]:
            seconds = at - before_at
            # ビット毎秒。再起動などで累計が戻ったときは 0 にする
            net = {"down": max(0, round((after[1] - before[1]) * 8 / seconds)), "up": max(0, round((after[2] - before[2]) * 8 / seconds))}
        before, before_at = after, at

        if not target or at - resolved_at >= RESOLVE_SECONDS:
            (reached, target), resolved_at = carrier(), at
            misses = 0 if reached else misses + 1
            if misses >= GIVE_UP:
                return
        if not target:
            continue  # グループが無いか、どのアンカーにも人が書いた説明文がある
        note = MARK + json.dumps({"at": int(at), "bat": battery(), "cpu": cpu(cores), "mem": memory(total), "net": net}, separators=(",", ":"))
        if not sh(CMUX, "workspace-action", "--workspace", target, "--action", "set-description", "--description", note):
            target = None  # 書き先が消えた。次の周期で探し直す


if __name__ == "__main__":
    main()
