#!/usr/bin/env python3
"""マシンの状態（バッテリー、CPU、メモリ、通信量）を数秒おきに集めて、cmux のサイドバー（sidebars/fleet.js）へ渡す。

カスタムサイドバーは、ファイルもコマンドも読めない。受け取れるのは cmux が渡すワークスペースの情報だけなので、
グループのアンカー（見出しの裏にあって、行としては出ないワークスペース）の説明文に `@sys {JSON}` を書いて渡す。
人が書いた説明文は上書きしない。

通信量は、OS が数えている送受信のバイト数の差分から出す。計測のための通信はしない。

cmux は、自分の中で起動したプロセスからの接続しか受けない。そのため launchd からは動かせず、cmux の中で開いた
シェル（.zshrc）が起こす。同時に動くのは 1 つだけで、2 つ目はすぐ終わる。起こした cmux が終わったら自分も終わり、
起動し直した cmux のシェルが、新しいものを起こす。
"""

import fcntl
import json
import os
import re
import shutil
import subprocess
import threading
import time
from datetime import datetime, timedelta, timezone

MARK = "@sys "
INTERVAL = 5  # 集めて書く間隔（秒）
GITHUB_INTERVAL = 5 * 60
GITHUB_MAX_AGE = 30 * 60
RESOLVE_SECONDS = 60  # 書き先を探し直す間隔
GIVE_UP = 6  # cmux に続けてこの回数届かなければ終わる
TAKEOVER_SECONDS = 15  # 前の cmux が起こしたものが終わるのを待つ長さ
LOCK = os.path.expanduser("~/.cache/cmux-sidebar-feed.lock")
CMUX = shutil.which("cmux") or "/Applications/cmux.app/Contents/Resources/bin/cmux"


def sh(*cmd, timeout=10):
    try:
        done = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except (OSError, UnicodeError, subprocess.TimeoutExpired):
        return ""
    return done.stdout if done.returncode == 0 else ""


def battery():
    """残量と、給電中かどうか。バッテリーの無いマシンでは None。"""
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


def tty_workspaces():
    """端末の tty から、それが属するワークスペースの ID（小文字）を引く表。cmux に聞けなければ None。"""
    try:
        windows = json.loads(sh(CMUX, "tree", "--all", "--json"))["windows"]
    except (ValueError, KeyError, TypeError):
        return None
    owners = {}
    try:
        for window in windows:
            for space in window["workspaces"]:
                for pane in space["panes"]:
                    for surface in pane["surfaces"]:
                        if surface.get("tty"):
                            owners[surface["tty"]] = space["id"].lower()
    except (KeyError, TypeError, AttributeError):
        return None
    return owners


def workspace_load(owners, table=None):
    """ワークスペースごとの、CPU の使用率（1 コアが 100）と、メモリの使用量（MB）。

    端末のプロセスと、その子孫を足す。エージェントが起こしたコマンドは端末から切り離されているので、
    tty ではなく親子の関係でたどる。メモリは RSS の合計で、共有している分は重ねて数える。
    親から切り離されて常駐したもの（親が launchd）と、コンテナの中のプロセスは入らない。
    """
    if table is None:
        table = sh("ps", "-Ao", "pid=,ppid=,tty=,%cpu=,rss=")
    rows = {}
    for line in table.splitlines():
        fields = line.split()
        if len(fields) != 5:
            continue
        try:
            rows[int(fields[0])] = (int(fields[1]), fields[2], float(fields[3]), int(fields[4]))
        except ValueError:
            continue
    found = {}

    def owner(pid):
        chain = []
        result = None
        while pid in rows and pid not in found and len(chain) < 64:
            chain.append(pid)
            if rows[pid][1] in owners:
                result = owners[rows[pid][1]]
                break
            pid = rows[pid][0]
        else:
            result = found.get(pid)
        for seen in chain:
            found[seen] = result
        return result

    load = {}
    for pid, (_, _, share, rss) in rows.items():
        space = owner(pid)
        if space:
            total = load.setdefault(space, [0.0, 0])
            total[0] += share
            total[1] += rss
    return {space: [round(share), round(rss / 1024)] for space, (share, rss) in load.items()}


def agent_states():
    path = os.pathsep.join((os.path.expanduser("~/.local/bin"), os.environ.get("PATH", "")))
    board = shutil.which("agent-board", path=path)
    if not board:
        return None
    try:
        rows = json.loads(sh(board, "--states", timeout=1))
    except ValueError:
        return None
    if not isinstance(rows, list):
        return None
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("phase"), str):
            return None
        if any(key not in row or not isinstance(row[key], (str, type(None))) for key in ("workspaceId", "surfaceId")):
            return None
    return rows


def github_counts():
    """全検索が成功したときだけ、レビュー依頼、自分の PR と CI 失敗、対応する Issue の件数を返す。"""
    def urls(kind, *filters):
        rows = json.loads(sh("gh", "search", kind, *filters, "--state=open", "--archived=false", "--limit", "200", "--json", "url"))
        if not isinstance(rows, list):
            raise ValueError("検索結果が配列ではない")
        result = set()
        for row in rows:
            url = row["url"]
            if not isinstance(url, str) or not url:
                raise ValueError("検索結果に URL が無い")
            result.add(url)
        return result

    try:
        login = sh("gh", "api", "user", "-q", ".login").strip()
        if not login:
            return None
        # 動きの無い古い Issue は数えない。直近 1 年に更新されたものだけにする
        recent = (">=" + (datetime.now(timezone.utc).date() - timedelta(days=365)).isoformat(),)
        reviews = urls("prs", "--review-requested=@me")
        authored = urls("prs", "--author=@me")
        failed = urls("prs", "--author=@me", "--checks=failure")
        assigned = urls("issues", "--assignee=@me", "--updated", *recent)
        owned = urls("issues", "--owner=" + login, "--updated", *recent)
        authored_issues = urls("issues", "--author=@me", "--updated", *recent)
        return {"rev": len(reviews), "pr": len(authored), "failed": len(failed), "iss": len(assigned | owned | authored_issues)}
    except (ValueError, KeyError, TypeError):
        return None


class GitHubFeed:
    def __init__(self):
        self.lock = threading.Lock()
        self.counts = None
        self.updated_at = 0

    def run(self):
        while True:
            counts = github_counts()
            if counts is not None:
                with self.lock:
                    self.counts = counts
                    self.updated_at = time.time()
            time.sleep(GITHUB_INTERVAL)

    def latest(self):
        with self.lock:
            if 0 <= time.time() - self.updated_at <= GITHUB_MAX_AGE:
                return self.counts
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


def cmux_pid():
    """自分を起こした cmux 本体のプロセス。親をたどって探す。見つからなければ None。"""
    pid = os.getpid()
    for _ in range(32):
        parent, _, command = sh("ps", "-o", "ppid=,comm=", "-p", str(pid)).strip().partition(" ")
        if command.strip().endswith("/Contents/MacOS/cmux"):
            return pid
        if not parent.isdigit() or int(parent) <= 1:
            return None
        pid = int(parent)
    return None


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def take_lock(host):
    """1 つだけ動くための錠。取れたらそのファイルを返す。同じ cmux のものがもう動いていれば None。

    錠には、持ち主を起こした cmux のプロセス番号を書いておく。別の cmux（起動し直す前のもの）が起こした
    持ち主は、その cmux が終わったのに気づいて終わるので、それを待って引き継ぐ。
    """
    os.makedirs(os.path.dirname(LOCK), exist_ok=True)
    lock = open(LOCK, "a+")
    for _ in range(TAKEOVER_SECONDS):
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            lock.seek(0)
            if lock.read().strip() == str(host):
                return None
            time.sleep(1)
            continue
        lock.seek(0)
        lock.truncate()
        lock.write(str(host))
        lock.flush()
        return lock
    return None


def main():
    host = cmux_pid()
    if not host:
        return  # cmux の外で起こされた。接続を受けてもらえない
    lock = take_lock(host)
    if not lock:
        return

    github = GitHubFeed()
    threading.Thread(target=github.run, daemon=True).start()
    cores = int(sh("sysctl", "-n", "hw.ncpu") or 0)
    total = int(sh("sysctl", "-n", "hw.memsize") or 0)
    target, resolved_at, misses = None, 0.0, 0
    owners, owners_at = None, 0.0
    before, before_at = counters(), time.time()
    while True:
        time.sleep(INTERVAL)
        if not alive(host):
            return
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
        payload = {"at": int(at), "bat": battery(), "cpu": cpu(cores), "mem": memory(total),
                   "net": net, "github": github.latest()}
        agents = agent_states()
        if agents is not None:
            payload["agents"] = agents
        if not owners or at - owners_at >= RESOLVE_SECONDS:
            owners, owners_at = tty_workspaces(), at
        if owners:
            payload["load"] = workspace_load(owners)
        note = MARK + json.dumps(payload, separators=(",", ":"))
        if not sh(CMUX, "workspace-action", "--workspace", target, "--action", "set-description", "--description", note):
            target = None  # 書き先が消えた。次の周期で探し直す


if __name__ == "__main__":
    main()
