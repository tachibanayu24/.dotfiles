#!/usr/bin/env python3
"""マシンの状態（バッテリー、CPU、メモリ、GPU、ディスク、通信量）を数秒おきに収集して、cmux のサイドバー（sidebars/fleet.js）へ渡す。

カスタムサイドバーは、ファイルもコマンドも読めない。参照できるのは cmux が渡すワークスペースの情報だけなので、
グループのアンカー（見出しに対応する、行としては表示されないワークスペース）の説明文に `@sys {JSON}` を書き込んで渡す。
人が書いた説明文は上書きしない。

通信量は、OS が記録している送受信のバイト数の差分から計算する。計測のための通信はしない。

別のマシンで開発するときの接続先（REMOTE_DEV_HOST）が設定されていれば、その状態と、接続先に接続したワークスペースの
ブランチも渡す。接続先には何もインストールせず、このファイルを SSH 越しに接続先の python3 へ渡して実行し（--probe）、結果を受け取る。

cmux は、cmux の中で起動したプロセスからの接続しか受け付けない。そのため launchd からは実行できず、cmux の中で開いた
シェル（.zshrc）が起動する。同時に動作するのは 1 つだけで、2 つ目はすぐ終了する。起動元の cmux が終了したら自分も終了し、
再起動した cmux のシェルが、新しいプロセスを起動する。
"""

from collections import Counter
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
import traceback
from datetime import datetime, timedelta, timezone

MARK = "@sys "
SYS_MAX_AGE = 30  # サイドバーが説明文を表示する秒数
INTERVAL = 5  # 収集して書き込む間隔（秒）
GITHUB_INTERVAL = 5 * 60
GITHUB_MAX_AGE = 30 * 60
DOCKER_INTERVAL = 30
DOCKER_MAX_AGE = 2 * 60
DOCKER_DISK_INTERVAL = 5 * 60  # ディスクの使用量は増減がゆっくりなので、間隔を空ける
DOCKER_DISK_TIMEOUT = 60
# 収集が終わってから次の間隔を待つので、タイムアウトした回と再取得の両方の所要時間を含める
DOCKER_DISK_MAX_AGE = 2 * (DOCKER_DISK_INTERVAL + DOCKER_DISK_TIMEOUT)
DOCKER_TOP = 30  # 内訳を渡すプロジェクトの数の上限。説明文が長くなりすぎるのを防ぐための上限で、通常はすべて渡される
REMOTE_INTERVAL = 15  # 別のマシンの状態を再取得する間隔
REMOTE_MAX_AGE = 60
REMOTE_TIMEOUT = 30
PROBE_SECONDS = 20  # 接続先での収集の締め切り。間に合わなかった値は省く。接続の時間を足しても REMOTE_TIMEOUT に収まるようにする
PROBE_PATIENCE = 8  # 接続先で docker ps と stats の応答を待つ秒数。info の 2 秒を足しても PROBE_SECONDS に収まるようにする
# パスワードの入力を求めず、接続できない相手は早めに諦める。取得のたびに接続し直さないよう、接続を再利用する
# 再利用している接続が切れていたら（スリープ、回線の切り替え）、15 秒で検出して再接続する
SSH_OPTIONS = ("-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3",
               "-o", "ControlMaster=auto",
               "-o", "ControlPath=" + os.path.expanduser("~/.cache/cmux-sidebar-feed-%C.sock"), "-o", "ControlPersist=60")
PROBE_PATH = ("/opt/homebrew/bin", "/usr/local/bin", os.path.expanduser("~/.local/bin"))
RESOLVE_SECONDS = 60  # 端末の所属先を調べ直す間隔
GIVE_UP = 6  # cmux への接続にこの回数続けて失敗したら終了する
TAKEOVER_SECONDS = 15  # 前の cmux が起動したプロセスの終了を待つ秒数
LOG = os.path.expanduser("~/.cache/cmux-sidebar-feed.log")  # 集計の不具合の記録
LOG_LIMIT = 100_000  # これを超えたら、書き直す（バイト）
LOCK = os.path.expanduser("~/.cache/cmux-sidebar-feed.lock")
CMUX = shutil.which("cmux") or "/Applications/cmux.app/Contents/Resources/bin/cmux"


def sh(*cmd, timeout=10, failure=""):
    try:
        done = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except (OSError, UnicodeError, subprocess.TimeoutExpired):
        return failure
    return done.stdout if done.returncode == 0 else failure


def battery():
    """残量と、給電中かどうかを返す。バッテリーの無いマシンでは None。"""
    out = sh("pmset", "-g", "batt")
    found = re.search(r"(\d+)%", out)
    return {"pct": int(found.group(1)), "ac": "AC Power" in out} if found else None


def memory(total):
    """使用率を返す。アクティビティモニタの「使用済みメモリ」と同じ数え方（アプリ、固定、圧縮）。"""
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
    """全プロセスの使用率の合計をコア数で割った概算値を返す。"""
    shares = sh("ps", "-A", "-o", "%cpu=").split()
    try:
        return {"pct": min(100, round(sum(float(x) for x in shares) / cores))} if shares and cores else None
    except (ValueError, OverflowError):
        return None


def gpu():
    """GPU の使用率を返す。取得できなければ None。"""
    found = re.search(r'"Device Utilization %"\s*=\s*(\d+)', sh("ioreg", "-r", "-d", "1", "-w", "0", "-c", "IOAccelerator"))
    return {"pct": min(100, int(found.group(1)))} if found else None


def swap(total):
    """スワップの使用量を、物理メモリに対する割合で返す。

    スワップの上限は使用量に合わせて OS が増減させるので、上限に対する割合は、少し使っただけでも高い値になる。
    """
    found = re.search(r"used = ([\d.]+)M", sh("sysctl", "-n", "vm.swapusage"))
    if not found or not total:
        return None
    return {"pct": min(100, round(float(found.group(1)) * 1024 * 1024 / total * 100))}


def counters():
    """既定の経路のインターフェースと、その受信、送信の累計バイト数を返す。"""
    route = re.search(r"interface: (\S+)", sh("route", "-n", "get", "default"))
    if not route:
        return None
    for line in sh("netstat", "-ibn", "-I", route.group(1)).splitlines():
        fields = line.split()
        # utun（VPN）の行には Address の列が無いので、列は行末から数える（末尾は Ibytes Opkts Oerrs Obytes Coll）
        if len(fields) >= 9 and fields[2].startswith("<Link"):
            try:
                return route.group(1), int(fields[-5]), int(fields[-2])
            except ValueError:
                return None
    return None


def rate(before, after, seconds):
    """2 回の累計の差から、現在の通信量（ビット毎秒）を計算する。インターフェースが変わっていれば None。"""
    if not before or not after or before[0] != after[0] or seconds <= 0:
        return None
    # 再起動などで累計が戻ったときは 0 にする
    return {"down": max(0, round((after[1] - before[1]) * 8 / seconds)), "up": max(0, round((after[2] - before[2]) * 8 / seconds))}


def disk():
    """起動ディスクの使用率を返す。同じコンテナのほかのボリュームが使っている分も含める。"""
    lines = sh("df", "-k", "/System/Volumes/Data").splitlines()
    fields = lines[-1].split() if len(lines) > 1 else []
    try:
        total, free = int(fields[1]), int(fields[3])
    except (IndexError, ValueError):
        return None
    return {"pct": round((total - free) / total * 100)} if total else None


def git_state(directory):
    """ブランチ名（detached HEAD ならコミットの短い ID）と、未コミットの変更があるかを返す。作業ツリーでなければ None。"""
    # 参照するだけなので、index のロックを取らない（同じ場所で作業しているエージェントの git と競合しないように）
    git = ("git", "--no-optional-locks", "-C", directory)
    branch = (sh(*git, "symbolic-ref", "--short", "-q", "HEAD", timeout=5).strip()
              or sh(*git, "rev-parse", "--short", "HEAD", timeout=5).strip())
    if not branch:
        return None
    # 正常な空出力だけが変更なしを意味する。確認できなければ変更印ごと省く
    status = sh(*git, "status", "--porcelain", timeout=5, failure=None)
    return [branch, bool(status.strip())] if status is not None else None


def tty_workspaces():
    """端末の tty から、所属するワークスペースの ID（小文字）を引く表を返す。cmux から取得できなければ None。"""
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
    """ワークスペースごとの、CPU の使用率（1 コアが 100）と、メモリの使用量（MiB）を返す。

    端末のプロセスとその子孫を合計する。エージェントが起動したコマンドは端末から切り離されているので、
    tty ではなく親子関係でたどる。メモリは RSS の合計で、共有メモリは重複して数える。
    親プロセスから切り離されて常駐しているプロセス（親が launchd）と、コンテナの中のプロセスは含まない。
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
AGENT_PORTS_SECONDS = 30  # エージェントのポートを再取得する間隔


def agent_ports(listing=None, command_of=None):
    """エージェント自身がリッスンしているポートを返す。開発用のサーバーと区別して、サイドバーに表示しないために渡す。

    取得できなければ None。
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
        if any(row.get(k) is not None and not isinstance(row[k], str) for k in ("agent", "cwd")):
            return None
        if any(key not in row or not isinstance(row[key], (str, type(None))) for key in ("workspaceId", "surfaceId")):
            return None
    return rows


def live_agents():
    """手元と接続先で集計対象がずれないよう、終了したセッションを除き、実行中の表記をそろえる。"""
    rows = agent_states()
    if rows is None:
        return None
    return [dict(row, phase="busy") if row["phase"] == "working" else row for row in rows if row["phase"] != "ended"]


def agent_reading(previous, rows):
    """成功した空の一覧も反映する。失敗したときに前回の取得時刻を更新しない。"""
    if rows is not None:
        return [{k: v for k, v in row.items() if k != "cwd"} for row in rows], time.time()
    return previous if previous and fresh(previous[1], SYS_MAX_AGE) else None


def github_counts():
    """全検索が成功したときだけ、レビュー依頼、自分の PR と CI 失敗、対応する Issue の件数を返す。"""
    def urls(kind, *filters):
        rows = json.loads(sh("gh", "search", kind, *filters, "--state=open", "--archived=false", "--limit", "200", "--json", "url"))
        if not isinstance(rows, list):
            raise ValueError("検索結果が配列ではありません")
        result = set()
        for row in rows:
            url = row["url"]
            if not isinstance(url, str) or not url:
                raise ValueError("検索結果に URL がありません")
            result.add(url)
        return result

    try:
        login = sh("gh", "api", "user", "-q", ".login").strip()
        if not login:
            return None
        # 更新の無い古い Issue は数えない。直近 1 年に更新されたものだけを対象にする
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


def mebibytes(text):
    """docker が出力するサイズ（227.3MiB など）を MiB に変換する。解析できなければ None。"""
    found = re.fullmatch(r"([\d.]+)\s*([A-Za-z]+)", text.strip())
    if not found or found.group(2) not in SIZE_UNITS:
        return None
    try:
        return float(found.group(1)) * SIZE_UNITS[found.group(2)] / 2**20
    except ValueError:
        return None


def docker_disk():
    """イメージ、コンテナ、ボリューム、ビルドキャッシュが使っているディスクの合計と、そのうち削除できる量（MiB）を返す。"""
    listing = sh("docker", "system", "df", "--format", "{{.Size}}\t{{.Reclaimable}}", timeout=DOCKER_DISK_TIMEOUT)
    if not listing:
        return None
    used, spare = 0.0, 0.0
    for line in listing.splitlines():
        size, _, reclaimable = line.partition("\t")
        # 削除できる量は「18.42GB (72%)」のように、割合が付くことがある
        size, reclaimable = mebibytes(size), mebibytes((reclaimable.split() or [""])[0])
        if size is None or reclaimable is None:
            return None
        used += size
        spare += reclaimable
    return [round(used), round(spare)]


def docker_usage(patience=None):
    """実行中のコンテナの数、CPU、メモリと、compose のプロジェクトごとの内訳を返す。Docker から取得できなければ None。

    メモリの使用率の分母は、コンテナごとの上限に関係なく VM の総メモリ。内訳はメモリの多い順。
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
    # ps と stats の間にコンテナが入れ替わることがある。件数は ps で確定し、一部だけの合計は表示しない
    result = {"n": len(projects)}
    if not projects:
        return result
    stats = sh("docker", "stats", "--no-stream", "--format", "{{.ID}}\t{{.CPUPerc}}\t{{.MemUsage}}",
               timeout=min(30, patience or 30))
    shares, sizes = {}, {}
    for line in stats.splitlines():
        fields = line.split("\t")
        if len(fields) != 3 or fields[0] not in projects:
            continue
        ident, percent, usage = fields
        memory = mebibytes(usage.partition("/")[0])
        if memory is not None:
            sizes[ident] = memory
        if re.fullmatch(r"\d+(?:\.\d+)?%?", percent):
            shares[ident] = float(percent.rstrip("%"))
    if len(shares) == len(projects):
        result["cpu"] = round(sum(shares.values()))
    if len(sizes) != len(projects):
        return result
    try:
        total = int(sh("docker", "info", "--format", "{{.MemTotal}}", timeout=min(2, patience or 2)))
        cap = round(total / 2**20) if total > 0 else None
    except (ValueError, OverflowError):
        cap = None
    groups = {}
    for ident, memory in sizes.items():
        group = groups.setdefault(projects[ident], [0, 0.0])
        group[0] += 1
        group[1] += memory
    ranked = sorted(groups.items(), key=lambda item: -item[1][1])
    return {**result, "mem": round(sum(sizes.values())), "cap": cap,
            "top": [[name, count, round(memory)] for name, (count, memory) in ranked[:DOCKER_TOP]],
            "more": max(0, len(ranked) - DOCKER_TOP)}


def gather(jobs, seconds):
    """{名前: 関数} を同時に実行し、seconds 秒以内に取得できた値を返す。間に合わなかったものと、失敗したものは含めない。"""
    found = {}

    def work(name, job):
        try:
            value = job()
        except (OSError, UnicodeError, subprocess.TimeoutExpired):
            return
        found[name] = value

    # プロセスの終了時に、間に合わなかったスレッドを待たないようにする
    threads = [threading.Thread(target=work, args=one, daemon=True) for one in jobs.items()]
    deadline = time.monotonic() + seconds
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(max(0, deadline - time.monotonic()))
    return dict(found)


def net_sample():
    return counters(), time.monotonic()


def net_rate():
    before, before_at = net_sample()
    time.sleep(1)
    after, after_at = net_sample()
    return rate(before, after, after_at - before_at)


def machine_metrics(cores, memsize, network, **specific):
    """手元と接続先の共通の収集項目。接続先では CPU 数とメモリ容量の取得も並列処理の締め切りに含める。"""
    return {"net": network, **specific, "cpu": lambda: cpu(cores()), "mem": lambda: memory(memsize()),
            "gpu": gpu, "disk": disk}


def probe(directories):
    """このマシンの状態と、渡された場所のブランチを返す。別のマシンから SSH 越しに、このファイルごと渡して実行する（remote_status）。"""
    # SSH の非対話シェルは PATH が最小限なので、Homebrew と自作のコマンドの場所を追加する
    os.environ["PATH"] = os.pathsep.join((os.environ.get("PATH", ""), *PROBE_PATH))
    # Docker や Git の応答が遅くても、ほかの値は締め切りまでに返す（返さないと、マシンごと停止しているように見える）
    # 容量の取得も締め切りに含める。容量は 1 回だけ取得し、使用率とスワップは片方が遅くても独立して返す
    total, lock = None, threading.Lock()

    def memsize():
        nonlocal total
        with lock:
            if total is None:
                total = int(sh("sysctl", "-n", "hw.memsize") or 0)
            return total

    metrics = machine_metrics(lambda: int(sh("sysctl", "-n", "hw.ncpu") or 0), memsize, net_rate,
                              swap=lambda: swap(memsize()))
    got = gather({
        **metrics,
        "agents": live_agents,
        "docker": lambda: docker_usage(patience=PROBE_PATIENCE),
        **{("git", directory): lambda directory=directory: git_state(directory) for directory in directories},
    }, PROBE_SECONDS)
    found = {name: got.get(name) for name in metrics}
    agents, containers = got.get("agents"), got.get("docker")
    if agents is not None:
        found["agents"] = agents
    if containers is not None:
        # ディスクは、取得に時間がかかるので渡さない
        found["docker"] = {key: containers[key] for key in ("n", "cpu", "mem", "cap", "top", "more") if key in containers}
    found["git"] = {directory: got[("git", directory)] for directory in directories if got.get(("git", directory))}
    return found


def remote_spaces(host, spaces=None):
    """host に接続しているワークスペースの ID（小文字）と、接続先での場所を返す。"""
    try:
        if spaces is None:
            spaces = json.loads(sh(CMUX, "workspace", "list", "--json"))["workspaces"]
        return {space["id"].lower(): space["current_directory"] for space in spaces
                if (space.get("remote") or {}).get("destination") == host and space.get("current_directory")}
    except (ValueError, KeyError, TypeError, AttributeError):
        return {}


def remote_status(host):
    """別のマシン（SSH の接続先）の状態と、そのマシンに接続しているワークスペースのブランチを返す。

    接続先には何もインストールせず、このファイルを標準入力から python3 に渡して実行し、probe の結果を受け取る。
    接続できなければ、停止中だと分かる値を返す。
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
    return {"name": host, "up": True, **found}


class Remote:
    """SSH が一時的に失敗しても最後の成功から 60 秒までは同じ一覧を使う。"""

    def __init__(self, host):
        self.host = host
        self.last = None

    def __call__(self):
        result = remote_status(self.host)
        now = time.time()
        if result["up"]:
            self.last = dict(result, at=int(now))
        if self.last and 0 <= now - self.last["at"] <= REMOTE_MAX_AGE:
            return self.last
        return result


def remote_payload(machine, spaces):
    # SSH の応答待ちに接続先や場所が変わるので、書き込む時点で ID に引き直す
    current = remote_spaces(machine["name"], spaces)
    result = machine.copy()
    branches = machine.get("git")
    if isinstance(branches, dict):
        result["git"] = {space: branches[place] for space, place in current.items() if place in branches}
    if "agents" in machine:
        rows = machine["agents"]
        counts = Counter(current.values())
        counts.update(row.get("cwd") for row in rows if row.get("cwd"))
        # 接続先の ID は手元で使えない。作業ディレクトリが双方で一意のときだけ対応させる
        targets = {cwd: key for key, cwd in current.items() if counts[cwd] == 2}
        result["agents"] = [dict({k: v for k, v in row.items() if k != "cwd"},
                                 workspaceId=targets.get(row.get("cwd")), surfaceId=None) for row in rows]
    return result


def record(failure):
    """集計の不具合をログに残す。このプロセスの標準エラーは捨てられるので、残さないと「表示されない」ことしか分からない。"""
    try:
        full = os.path.exists(LOG) and os.path.getsize(LOG) > LOG_LIMIT
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "w" if full else "a") as out:
            out.write(time.strftime("%Y-%m-%d %H:%M:%S ") + failure + "\n")
    except OSError:
        pass


def fresh(at, max_age):
    return at is not None and 0 <= time.time() - at < max_age


class Feed:
    """時間のかかる集計を、別のスレッドで一定の間隔で再実行する。古くなった値と、取得できなかった値は渡さない。"""

    def __init__(self, collect, interval, max_age, keep_last=True):
        self.collect, self.interval, self.max_age = collect, interval, max_age
        self.keep_last = keep_last  # 取得できなかったときに、前回の値を期限まで使い続けるか
        self.lock = threading.Lock()
        self.value = None
        self.updated_at = None
        self.failure = None  # 直前の集計の不具合。同じ不具合を繰り返し記録しないために保持する

    def run(self):
        while True:
            try:
                value, failure = self.collect(), None
            except Exception:  # 想定外の形式の応答でスレッドが終了すると、その値が二度と更新されなくなる
                value, failure = None, traceback.format_exc()
            if failure and failure != self.failure:
                record(failure)
            self.failure = failure
            with self.lock:
                if value is not None:
                    self.value = value
                    self.updated_at = time.time()
                elif not self.keep_last:
                    self.updated_at = None
            time.sleep(self.interval)

    def latest(self):
        with self.lock:
            if fresh(self.updated_at, self.max_age):
                return self.value
            return None


def carrier():
    """cmux に接続できたかどうか、書き込み先のアンカーとワークスペースの一覧を返す。説明文が空か、以前自分が書いたものだけを選ぶ。無ければ None。"""
    try:
        groups = json.loads(sh(CMUX, "workspace-group", "list", "--json"))["groups"]
        spaces = json.loads(sh(CMUX, "workspace", "list", "--json"))["workspaces"]
        notes = {space["ref"]: space.get("description") or "" for space in spaces}
    except (ValueError, KeyError, TypeError, AttributeError):
        return False, None, []
    for group in groups:
        ref = group.get("anchor_workspace_ref")
        if ref in notes and (not notes[ref] or notes[ref].startswith(MARK)):
            return True, ref, spaces
    return True, None, spaces


def cmux_pid():
    """自分を起動した cmux 本体の PID を、親プロセスをたどって返す。見つからなければ None。"""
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
    """同時に 1 つだけ動作させるためのロックを取る。取れたらそのファイルを返す。同じ cmux のプロセスが既に動作していれば None。

    ロックファイルには、所有者を起動した cmux のプロセス番号を書いておく。別の cmux（再起動する前のもの）が起動した
    所有者は、その cmux の終了を検出して終了するので、それを待って引き継ぐ。
    """
    os.makedirs(os.path.dirname(LOCK), exist_ok=True)
    lock = open(LOCK, "a+")
    waited = 0
    while True:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            lock.seek(0)
            owner = lock.read().strip()
            # 再起動前の cmux が終了済みなら、古い収集処理が長引いても引き継ぎを諦めない
            if owner == str(host) or not alive(host) or (
                    waited >= TAKEOVER_SECONDS and (not owner.isdigit() or alive(int(owner)))):
                lock.close()
                return None
            time.sleep(1)
            waited += 1
            continue
        lock.seek(0)
        lock.truncate()
        lock.write(str(host))
        lock.flush()
        return lock


def watch_owner(host, leave):
    # 収集が止まっていても、再起動した cmux にロックを引き継げるようにする
    while alive(host):
        time.sleep(1)
    leave(0)


def main():
    host = cmux_pid()
    if not host:
        return  # cmux の外で起動された場合は、cmux が接続を受け付けない
    lock = take_lock(host)
    if not lock:
        return

    threading.Thread(target=watch_owner, args=(host, os._exit), daemon=True).start()
    github = Feed(github_counts, GITHUB_INTERVAL, GITHUB_MAX_AGE)
    threading.Thread(target=github.run, daemon=True).start()
    # Docker が停止したら、すぐに表示を消す
    docker = Feed(docker_usage, DOCKER_INTERVAL, DOCKER_MAX_AGE, keep_last=False)
    threading.Thread(target=docker.run, daemon=True).start()
    # system df の応答を待つあいだも ps と stats は続けて取得する
    storage = Feed(docker_disk, DOCKER_DISK_INTERVAL, DOCKER_DISK_MAX_AGE)
    threading.Thread(target=storage.run, daemon=True).start()
    # 別のマシンで開発するときの接続先（.zshrc の rshell と同じ）。設定していないマシンでは何もしない
    far = os.environ.get("REMOTE_DEV_HOST")
    remote = Feed(Remote(far), REMOTE_INTERVAL, REMOTE_MAX_AGE, keep_last=False) if far else None
    if remote:
        threading.Thread(target=remote.run, daemon=True).start()
    cores = int(sh("sysctl", "-n", "hw.ncpu") or 0)
    total = int(sh("sysctl", "-n", "hw.memsize") or 0)
    # 別のマシンの状態と並べたときに見分けるための、このマシンの名前
    name = sh("scutil", "--get", "LocalHostName").strip() or None
    misses = 0
    owners, owners_at = None, 0.0
    agents = None
    # ポートの所有者ごとに ps を実行するので、完了を待つとほかの値が期限切れになる
    ports = Feed(agent_ports, AGENT_PORTS_SECONDS, 2 * AGENT_PORTS_SECONDS, keep_last=False)
    threading.Thread(target=ports.run, daemon=True).start()
    before, before_at = net_sample()
    while True:
        time.sleep(INTERVAL)
        if not alive(host):
            return
        after, at = net_sample()
        net = rate(before, after, at - before_at)
        before, before_at = after, at

        readings = {}
        metrics = machine_metrics(lambda: cores, lambda: total, lambda: net, bat=battery)
        for key, read in metrics.items():
            readings[key] = read(), time.time()
        if not owners or not fresh(owners_at, RESOLVE_SECONDS):
            owners, owners_at = tty_workspaces(), time.time()
        if owners:
            readings["load"] = workspace_load(owners), time.time()
        agents = agent_reading(agents, live_agents())
        if agents is not None:
            readings["agents"] = agents
        # 収集中に人が説明文を編集することがあるので、書き込む直前に毎回確認する
        reached, target, spaces = carrier()
        misses = 0 if reached else misses + 1
        if misses >= GIVE_UP:
            return
        if not target:
            continue
        # 書き込んだあともサイドバーが各項目の取得時刻から表示期限を判定できるようにする
        payload = {"name": name, "github": github.latest(), "collectedAt": {}}
        for key, (value, stamp) in readings.items():
            if fresh(stamp, SYS_MAX_AGE):
                payload[key] = value
                payload["collectedAt"][key] = int(stamp)
        containers = docker.latest()
        if containers is not None:
            payload["docker"] = {**containers, "disk": storage.latest()}
        if remote:
            # 初回の収集中や期限切れのときも、ワークスペースの所属先は変わらない
            payload["remote"] = remote_payload(remote.latest() or {"name": far}, spaces)
        own_ports = ports.latest()
        if own_ports is not None:
            payload["agentPorts"] = own_ports
        payload["at"] = int(time.time())
        note = MARK + json.dumps(payload, separators=(",", ":"))
        sh(CMUX, "workspace-action", "--workspace", target, "--action", "set-description", "--description", note)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--probe"]:
        print(json.dumps(probe(sys.argv[2:]), separators=(",", ":")))
    else:
        main()
