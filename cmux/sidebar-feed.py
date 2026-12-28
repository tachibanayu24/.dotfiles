#!/usr/bin/env python3
"""マシンの状態（バッテリー、CPU、メモリ、通信量）を数秒おきに集めて、cmux のサイドバー（sidebars/fleet.js）へ渡す。

カスタムサイドバーは、ファイルもコマンドも読めない。受け取れるのは cmux が渡すワークスペースの情報だけなので、
グループのアンカー（見出しの裏にあって、行としては出ないワークスペース）の説明文に `@sys {JSON}` を書いて渡す。
人が書いた説明文は上書きしない。

通信量は、OS が数えている送受信のバイト数の差分から出す。計測のための通信はしない。

別のマシンで開発するときの接続先（REMOTE_DEV_HOST）が決めてあれば、その状態と、そこにつないだワークスペースの
ブランチも渡す。接続先には何も置かず、このファイルを SSH 越しに接続先の python3 へ流して（--probe）、結果を受け取る。

cmux は、自分の中で起動したプロセスからの接続しか受けない。そのため launchd からは動かせず、cmux の中で開いた
シェル（.zshrc）が起こす。同時に動くのは 1 つだけで、2 つ目はすぐ終わる。起こした cmux が終わったら自分も終わり、
起動し直した cmux のシェルが、新しいものを起こす。
"""

import fcntl
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import threading
import time
from datetime import datetime, timedelta, timezone

MARK = "@sys "
INTERVAL = 5  # 集めて書く間隔（秒）
GITHUB_INTERVAL = 5 * 60
GITHUB_MAX_AGE = 30 * 60
DOCKER_INTERVAL = 30
DOCKER_MAX_AGE = 2 * 60
DOCKER_DISK_INTERVAL = 5 * 60  # ディスクの使用量は増減がゆっくりなので、間隔を空ける
DOCKER_TOP = 30  # 内訳を渡すプロジェクトの数の上限。説明文を膨らませすぎないための歯止めで、ふつうは全部渡る
REMOTE_INTERVAL = 15  # 別のマシンの状態を取り直す間隔
REMOTE_MAX_AGE = 60
REMOTE_TIMEOUT = 30
PROBE_PATIENCE = 8  # 接続先で docker の応答を待つ長さ。2 回待っても REMOTE_TIMEOUT に収まるようにする
# パスワードを聞かせず、つながらない相手は早く諦める。取り直すたびにつなぎ直さないよう、接続を使い回す
# 使い回している接続が切れていたら（スリープ、回線の切り替え）、15 秒で気づいてつなぎ直す
SSH_OPTIONS = ("-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3",
               "-o", "ControlMaster=auto",
               "-o", "ControlPath=" + os.path.expanduser("~/.cache/cmux-sidebar-feed-%C.sock"), "-o", "ControlPersist=60")
PROBE_PATH = ("/opt/homebrew/bin", "/usr/local/bin", os.path.expanduser("~/.local/bin"))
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


def rate(before, after, seconds):
    """2 回の累計の差から、いま流れている通信量（ビット毎秒）。インターフェースが変わっていれば None。"""
    if not before or not after or before[0] != after[0] or seconds <= 0:
        return None
    # 再起動などで累計が戻ったときは 0 にする
    return {"down": max(0, round((after[1] - before[1]) * 8 / seconds)), "up": max(0, round((after[2] - before[2]) * 8 / seconds))}


def disk():
    """起動ディスクの、使っている割合。同じコンテナのほかのボリュームが使っている分も入れる。"""
    lines = sh("df", "-k", "/System/Volumes/Data").splitlines()
    fields = lines[-1].split() if len(lines) > 1 else []
    try:
        total, free = int(fields[1]), int(fields[3])
    except (IndexError, ValueError):
        return None
    return {"pct": round((total - free) / total * 100)} if total else None


def git_state(directory):
    """ブランチ名（切り離されていればコミットの短い ID）と、コミットしていない変更があるか。作業ツリーでなければ None。"""
    # 見るだけなので、索引の錠を取らない（そこで作業しているエージェントの git とぶつからないように）
    git = ("git", "--no-optional-locks", "-C", directory)
    branch = (sh(*git, "symbolic-ref", "--short", "-q", "HEAD", timeout=5).strip()
              or sh(*git, "rev-parse", "--short", "HEAD", timeout=5).strip())
    if not branch:
        return None
    return [branch, bool(sh(*git, "status", "--porcelain", timeout=5).strip())]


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


# 自分で内部用のポートを開くエージェントの、実行ファイルの名前
PORT_OWNING_AGENTS = ("claude",)
AGENT_PORTS_SECONDS = 30  # エージェントのポートを調べ直す間隔


def agent_ports(listing=None, command_of=None):
    """エージェント自身が待ち受けているポート。開発用のサーバーと区別して、サイドバーに出さないために渡す。

    調べられなければ None。
    """
    if listing is None:
        listing = sh("lsof", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpn")
        if not listing:
            return None
    if command_of is None:
        def command_of(pid):
            return sh("ps", "-o", "comm=", "-p", str(pid)).strip()
    ports, wanted = set(), {}
    pid = None
    for line in listing.splitlines():
        if line.startswith("p") and line[1:].isdigit():
            pid = int(line[1:])
            if pid not in wanted:
                wanted[pid] = os.path.basename(command_of(pid)) in PORT_OWNING_AGENTS
        elif line.startswith("n") and pid is not None and wanted[pid]:
            port = line.rpartition(":")[2]
            if port.isdigit():
                ports.add(int(port))
    return sorted(ports)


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


SIZE_UNITS = {"B": 1, "kB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12, "KiB": 2**10, "MiB": 2**20, "GiB": 2**30, "TiB": 2**40}


def megabytes(text):
    """docker が書く大きさ（227.3MiB など）を MB にする。読めなければ None。"""
    found = re.fullmatch(r"([\d.]+)\s*([A-Za-z]+)", text.strip())
    if not found or found.group(2) not in SIZE_UNITS:
        return None
    try:
        return float(found.group(1)) * SIZE_UNITS[found.group(2)] / 2**20
    except ValueError:
        return None


_DOCKER_DISK = {"at": 0.0, "value": None}


def docker_disk(now=None):
    """イメージ、コンテナ、ボリューム、ビルドキャッシュが使っているディスクの合計と、そのうち消せる量（MB）。

    取れなければ None。前に取ってから DOCKER_DISK_INTERVAL が経つまでは、覚えておいた値を返す。
    """
    now = time.time() if now is None else now
    if _DOCKER_DISK["value"] is not None and 0 <= now - _DOCKER_DISK["at"] < DOCKER_DISK_INTERVAL:
        return _DOCKER_DISK["value"]
    listing = subprocess.run(["docker", "system", "df", "--format", "{{.Size}}\t{{.Reclaimable}}"],
                             capture_output=True, text=True, timeout=60)
    if listing.returncode != 0:
        return None
    used, spare = 0.0, 0.0
    for line in listing.stdout.splitlines():
        size, _, reclaimable = line.partition("\t")
        # 消せる量は「18.42GB (72%)」のように、割合が付くことがある
        size, reclaimable = megabytes(size), megabytes((reclaimable.split() or [""])[0])
        if size is None or reclaimable is None:
            return None
        used += size
        spare += reclaimable
    _DOCKER_DISK.update(at=now, value=[round(used), round(spare)])
    return _DOCKER_DISK["value"]


def docker_usage(disk=True, patience=None):
    """動いているコンテナの数、CPU、メモリ、ディスクと、compose のプロジェクトごとの内訳。Docker に聞けなければ None。

    メモリの上限は、コンテナに制限が無ければ VM に割り当てた量になる。内訳はメモリの多い順。
    ディスクは調べるのに時間がかかるので、disk=False で省ける。patience は、応答を待つ長さの上限（秒）。
    """
    if not shutil.which("docker"):
        return None
    listing = subprocess.run(["docker", "ps", "--format", '{{.ID}}\t{{.Names}}\t{{.Label "com.docker.compose.project"}}'],
                             capture_output=True, text=True, timeout=min(20, patience or 20))
    if listing.returncode != 0:
        return None  # Docker が起動していない
    projects = {}
    for line in listing.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) == 3:
            projects[fields[0]] = fields[2] or fields[1]
    disk = docker_disk() if disk else None
    if not projects:
        return {"n": 0, "disk": disk}
    stats = subprocess.run(["docker", "stats", "--no-stream", "--format", "{{.ID}}\t{{.CPUPerc}}\t{{.MemUsage}}"],
                           capture_output=True, text=True, timeout=min(30, patience or 30))
    if stats.returncode != 0:
        return None
    share, used, cap, groups = 0.0, 0.0, 0.0, {}
    for line in stats.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) != 3 or fields[0] not in projects:
            continue
        usage, _, limit = fields[2].partition("/")
        memory, ceiling = megabytes(usage), megabytes(limit)
        try:
            percent = float(fields[1].rstrip("%"))
        except ValueError:
            continue
        if memory is None:
            continue
        share += percent
        used += memory
        cap = max(cap, ceiling or 0)
        group = groups.setdefault(projects[fields[0]], [0, 0.0])
        group[0] += 1
        group[1] += memory
    ranked = sorted(groups.items(), key=lambda item: -item[1][1])
    return {"n": sum(count for count, _ in groups.values()), "cpu": round(share), "mem": round(used), "cap": round(cap),
            "top": [[name, count, round(memory)] for name, (count, memory) in ranked[:DOCKER_TOP]],
            "more": max(0, len(ranked) - DOCKER_TOP), "disk": disk}


def probe(directories):
    """このマシンの状態と、渡された場所のブランチ。別のマシンから SSH 越しに、このファイルごと流して使う（remote_status）。"""
    # SSH の非対話のシェルは PATH が最小限なので、Homebrew と自分のコマンドの場所を足す
    os.environ["PATH"] = os.pathsep.join((os.environ.get("PATH", ""), *PROBE_PATH))
    cores = int(sh("sysctl", "-n", "hw.ncpu") or 0)
    total = int(sh("sysctl", "-n", "hw.memsize") or 0)
    before, before_at = counters(), time.time()
    time.sleep(1)
    after, after_at = counters(), time.time()
    found = {"cpu": cpu(cores), "mem": memory(total), "disk": disk(), "net": rate(before, after, after_at - before_at)}
    agents = agent_states()
    if agents is not None:
        found["agents"] = {"run": sum(1 for row in agents if row["phase"] == "busy"), "all": len(agents)}
    try:
        containers = docker_usage(disk=False, patience=PROBE_PATIENCE)
    except (OSError, UnicodeError, subprocess.TimeoutExpired):
        containers = None  # Docker が固まっていても、ほかの値は返す
    if containers is not None:
        found["docker"] = {key: containers[key] for key in ("n", "cpu", "mem", "cap") if key in containers}
    states = {directory: git_state(directory) for directory in directories}
    found["git"] = {directory: state for directory, state in states.items() if state}
    return found


def remote_spaces(host):
    """host につないでいるワークスペースの ID（小文字）と、向こうでの場所。"""
    try:
        spaces = json.loads(sh(CMUX, "workspace", "list", "--json"))["workspaces"]
        return {space["id"].lower(): space["current_directory"] for space in spaces
                if (space.get("remote") or {}).get("destination") == host and space.get("current_directory")}
    except (ValueError, KeyError, TypeError, AttributeError):
        return {}


def remote_status(host):
    """別のマシン（SSH の接続先）の状態と、そこにつないでいるワークスペースのブランチ。

    向こうには何も置かず、このファイルを標準入力から python3 に流して、probe の結果を受け取る。
    つながらなければ、止まっていると分かる値を返す。
    """
    spaces = remote_spaces(host)
    command = " ".join(["/usr/bin/python3", "-", "--probe", *(shlex.quote(place) for place in sorted(set(spaces.values())))])
    down = {"name": host, "up": False}
    try:
        with open(__file__) as source:
            done = subprocess.run(["ssh", *SSH_OPTIONS, host, command], stdin=source, capture_output=True, text=True, timeout=REMOTE_TIMEOUT)
        found = json.loads(done.stdout) if done.returncode == 0 else None
    except (OSError, ValueError, UnicodeError, subprocess.TimeoutExpired):
        return down
    if not isinstance(found, dict):
        return down
    branches = found.pop("git", None)
    branches = branches if isinstance(branches, dict) else {}
    return {"name": host, "up": True, **found, "git": {space: branches[place] for space, place in spaces.items() if place in branches}}


class Feed:
    """時間のかかる集計を、別のスレッドで決まった間隔で取り直す。古くなった値と、取れなかった値は渡さない。"""

    def __init__(self, collect, interval, max_age, keep_last=True):
        self.collect, self.interval, self.max_age = collect, interval, max_age
        self.keep_last = keep_last  # 取れなかったときに、前の値を期限まで使い続けるか
        self.lock = threading.Lock()
        self.value = None
        self.updated_at = 0

    def run(self):
        while True:
            try:
                value = self.collect()
            except Exception:  # 想定していない形の応答でスレッドが死ぬと、その値が二度と更新されない
                value = None
            with self.lock:
                if value is not None:
                    self.value = value
                    self.updated_at = time.time()
                elif not self.keep_last:
                    self.updated_at = 0
            time.sleep(self.interval)

    def latest(self):
        with self.lock:
            if 0 <= time.time() - self.updated_at <= self.max_age:
                return self.value
            return None


def carrier():
    """cmux に届いたかどうかと、書き先のアンカー。説明文が空か、前に自分が書いたものだけを選ぶ。無ければ None。"""
    try:
        groups = json.loads(sh(CMUX, "workspace-group", "list", "--json"))["groups"]
        spaces = json.loads(sh(CMUX, "workspace", "list", "--json"))["workspaces"]
        notes = {space["ref"]: space.get("description") or "" for space in spaces}
    except (ValueError, KeyError, TypeError, AttributeError):
        return False, None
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

    github = Feed(github_counts, GITHUB_INTERVAL, GITHUB_MAX_AGE)
    threading.Thread(target=github.run, daemon=True).start()
    # Docker を止めたら、すぐに表示から消す
    docker = Feed(docker_usage, DOCKER_INTERVAL, DOCKER_MAX_AGE, keep_last=False)
    threading.Thread(target=docker.run, daemon=True).start()
    # 別のマシンで開発するときの接続先（.zshrc の rshell と同じ）。決めていないマシンでは何もしない
    far = os.environ.get("REMOTE_DEV_HOST")
    remote = Feed(lambda: remote_status(far), REMOTE_INTERVAL, REMOTE_MAX_AGE, keep_last=False) if far else None
    if remote:
        threading.Thread(target=remote.run, daemon=True).start()
    cores = int(sh("sysctl", "-n", "hw.ncpu") or 0)
    total = int(sh("sysctl", "-n", "hw.memsize") or 0)
    # 別のマシンの状態と並べたときに見分けるための、このマシンの名前
    name = sh("scutil", "--get", "LocalHostName").strip() or None
    target, resolved_at, misses = None, 0.0, 0
    owners, owners_at = None, 0.0
    own_ports, own_ports_at = None, 0.0
    before, before_at = counters(), time.time()
    while True:
        time.sleep(INTERVAL)
        if not alive(host):
            return
        after, at = counters(), time.time()
        net = rate(before, after, at - before_at)
        before, before_at = after, at

        if not target or at - resolved_at >= RESOLVE_SECONDS:
            (reached, target), resolved_at = carrier(), at
            misses = 0 if reached else misses + 1
            if misses >= GIVE_UP:
                return
        if not target:
            continue  # グループが無いか、どのアンカーにも人が書いた説明文がある
        payload = {"at": int(at), "name": name, "bat": battery(), "cpu": cpu(cores), "mem": memory(total),
                   "net": net, "github": github.latest()}
        containers = docker.latest()
        if containers is not None:
            payload["docker"] = containers
        agents = agent_states()
        if agents is not None:
            payload["agents"] = agents
        machine = remote.latest() if remote else None
        if machine is not None:
            payload["remote"] = machine
        if at - own_ports_at >= AGENT_PORTS_SECONDS:
            own_ports, own_ports_at = agent_ports(), at
        if own_ports is not None:
            payload["agentPorts"] = own_ports
        if not owners or at - owners_at >= RESOLVE_SECONDS:
            owners, owners_at = tty_workspaces(), at
        if owners:
            payload["load"] = workspace_load(owners)
        note = MARK + json.dumps(payload, separators=(",", ":"))
        if not sh(CMUX, "workspace-action", "--workspace", target, "--action", "set-description", "--description", note):
            target = None  # 書き先が消えた。次の周期で探し直す


if __name__ == "__main__":
    if sys.argv[1:2] == ["--probe"]:
        print(json.dumps(probe(sys.argv[2:]), separators=(",", ":")))
    else:
        main()
