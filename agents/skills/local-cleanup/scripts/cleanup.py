#!/usr/bin/env python3
"""手元のマシンの掃除。

    cleanup.py scan [--root DIR]...        調査だけを行う。削除できるものの一覧を表示し、計画として保存する
    cleanup.py apply ID...                 そのまま削除できる項目を削除する
    cleanup.py apply --confirmed ID...     確認が必要な項目を削除する（本人が番号を挙げて承認したものだけ）

apply は、計画に書かれた名前をもとに条件を再確認してから削除する。条件が変わっていたら削除せずに残す。
実行するコマンドはこのファイルに書かれたものだけで、計画ファイルからは読み込まない。
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

# 削除してよい生成物の名前。この名前に一致し、Git が無視していて、追跡されたファイルを含まないものだけを削除する
ARTIFACT_NAMES = ("node_modules", ".next", "dist", "target", ".venv", ".turbo")
STALE_DAYS = 30          # これより長く更新していないリポジトリの生成物と、これより古い stash を対象にする
PLAN_TTL = 30 * 60       # 計画の有効期間（秒）
REPO_DEPTH = 4           # リポジトリを探す深さ
ARTIFACT_DEPTH = 5       # リポジトリの中で生成物を探す深さ
STOPPED = ("exited", "created", "dead")
PLAN_PATH = Path.home() / ".cache/local-cleanup/plan.json"
SUBPROCESS_ENV = {
    "GIT_OPTIONAL_LOCKS": "0",       # git status が index を書き換えないようにする
    "GIT_TERMINAL_PROMPT": "0",
    "HOMEBREW_NO_AUTO_UPDATE": "1",
}

# サイズを測るディレクトリと、削除するコマンド。
# (種類, コマンド, 場所を取得する引数, 場所の下の階層, 削除する引数, 表示名, 削除されるのが使われていない分だけか)
DIR_CACHES = (
    ("npm-cache", "npm", ("config", "get", "cache"), "_cacache", ("cache", "clean", "--force"), "npm のキャッシュ", False),
    ("pnpm-store", "pnpm", ("store", "path"), "", ("store", "prune"), "pnpm の store", True),
    ("uv-cache", "uv", ("cache", "dir"), "", ("cache", "prune"), "uv のキャッシュ", True),
    ("pip-cache", "pip3", ("cache", "dir"), "", ("cache", "purge"), "pip のキャッシュ", False),
)


def run(cmd, cwd=None, timeout=60):
    """(終了コード, 標準出力, 標準エラー) を返す。起動できないときとタイムアウトのときは、終了コードが None"""
    try:
        done = subprocess.run([str(c) for c in cmd], cwd=cwd, timeout=timeout, capture_output=True, text=True,
                              errors="replace", stdin=subprocess.DEVNULL, env={**os.environ, **SUBPROCESS_ENV})
        return done.returncode, done.stdout, done.stderr
    except (OSError, subprocess.TimeoutExpired) as error:
        return None, "", str(error)


def git(repo, *args):
    return run(["git", "-C", repo, *args])


def last_line(text):
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return lines[-1] if lines else ""


def du_kb(path):
    code, out, _ = run(["du", "-sk", path], timeout=300)
    try:
        return int(out.split()[0])
    except (IndexError, ValueError):
        return None


def human(kb):
    if kb is None:
        return "?"
    value, unit = float(kb), "KB"
    for unit in ("KB", "MB", "GB", "TB"):
        if value < 1024 or unit == "TB":
            break
        value /= 1024
    return f"{value:.0f} {unit}" if unit == "KB" or value >= 100 else f"{value:.1f} {unit}"


def parse_size_kb(text):
    """docker が出す "433.3MB"、"405.5kB" を KB に変換する"""
    match = re.match(r"\s*([\d.]+)\s*([kKMGT]?)i?B", text or "")
    if not match:
        return None
    scale = {"": 1 / 1000, "k": 1, "K": 1, "M": 1000, "G": 1000 ** 2, "T": 1000 ** 3}[match.group(2)]
    return int(float(match.group(1)) * scale)


def short(path):
    home = str(Path.home())
    return "~" + path[len(home):] if path == home or path.startswith(home + os.sep) else path


def days_ago(epoch):
    return int((time.time() - epoch) // 86400)


def process_cwds():
    """実行中のプロセスの作業ディレクトリを返す。取得できなければ None（そのときは、すべての場所を使用中として扱う）"""
    _, out, _ = run(["lsof", "-a", "-d", "cwd", "-Fn"], timeout=30)
    paths = [os.path.realpath(line[1:]) for line in out.splitlines() if line.startswith("n/")]
    return paths or None


def is_busy(path, cwds):
    if cwds is None:
        return True
    root = os.path.realpath(path)
    return any(cwd == root or cwd.startswith(root + os.sep) for cwd in cwds)


def item(tier, kind, title, data, size_kb=None, size_text=None, detail=(), upper=False):
    """upper は、size_kb が全体の大きさで、実際に削除されるのはその一部であることを表す"""
    return {"tier": tier, "kind": kind, "title": title, "data": data,
            "size_kb": size_kb, "size_text": size_text, "size_upper": upper, "detail": list(detail)}


# ---------- Git ----------

def find_repos(roots):
    repos = []
    for root in roots:
        root = os.path.realpath(root)
        for dirpath, dirnames, filenames in os.walk(root):
            if ".git" in dirnames:
                repos.append(dirpath)
                dirnames[:] = []
            elif ".git" in filenames:
                dirnames[:] = []    # worktree とサブモジュール。本体のリポジトリの側で調査する
            elif dirpath.count(os.sep) - root.count(os.sep) >= REPO_DEPTH:
                dirnames[:] = []
            else:
                dirnames[:] = [d for d in dirnames if d not in ARTIFACT_NAMES]
    return sorted(set(repos))


def base_ref(repo):
    """マージ済みかどうかを比較する対象と、既定のブランチ名を返す"""
    code, out, _ = git(repo, "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD")
    ref = out.strip()
    if code == 0 and ref and git(repo, "rev-parse", "--verify", "--quiet", ref)[0] == 0:
        return ref, ref.split("/", 1)[1]
    for name in ("main", "master"):
        if git(repo, "rev-parse", "--verify", "--quiet", f"refs/heads/{name}")[0] == 0:
            return name, name
    return None, None


def is_ancestor(repo, sha, base):
    return git(repo, "merge-base", "--is-ancestor", sha, base)[0] == 0


def list_branches(repo):
    """ブランチ名 -> (コミット, チェックアウトしている worktree のパス)"""
    fmt = "%(refname:short)%00%(objectname)%00%(worktreepath)"
    code, out, _ = git(repo, "for-each-ref", f"--format={fmt}", "refs/heads")
    if code != 0:
        return None
    branches = {}
    for line in out.splitlines():
        name, sha, worktree = line.split("\0")
        branches[name] = (sha, worktree)
    return branches


def list_worktrees(repo):
    code, out, _ = git(repo, "worktree", "list", "--porcelain")
    if code != 0:
        return None
    entries = []
    for line in out.splitlines():
        if line.startswith("worktree "):
            entries.append({"path": line[len("worktree "):]})
        elif line and entries:
            key, _, value = line.partition(" ")
            entries[-1][key] = value or True
    return entries


def merged_prs(repo):
    """マージされた PR を (ブランチ名, 先頭のコミット) で引ける辞書を返す。GitHub でなければ空、取得できなければ None"""
    _, out, _ = git(repo, "remote", "get-url", "origin")
    if "github.com" not in out:
        return {}
    code, out, _ = run(["gh", "pr", "list", "--state", "merged", "--limit", "200",
                        "--json", "number,headRefName,headRefOid,url"], cwd=repo, timeout=30)
    if code != 0:
        return None
    try:
        return {(pr["headRefName"], pr["headRefOid"]): pr for pr in json.loads(out)}
    except (ValueError, KeyError, TypeError):
        return None


def pr_still_merged(repo, number, sha):
    code, out, _ = run(["gh", "pr", "view", str(number), "--json", "state,headRefOid"], cwd=repo, timeout=30)
    if code != 0:
        return False
    try:
        pr = json.loads(out)
    except ValueError:
        return False
    return pr.get("state") == "MERGED" and pr.get("headRefOid") == sha


def contains_repo(path):
    """path の中に別のリポジトリがあるかを返す（pip install -e git+… が作る .venv/src/<名前> など）。未コミットの変更は作り直せない"""
    return any(".git" in dirnames or ".git" in filenames for _, dirnames, filenames in os.walk(path))


def changed_since(path, epoch):
    """path か、その中のファイルやディレクトリが、epoch よりあとに作成または変更されたかを返す。調べられなければ True"""
    def fail(error):
        raise error

    try:
        if os.lstat(path).st_ctime > epoch:
            return True
        if os.path.islink(path) or not os.path.isdir(path):
            return False
        return any(os.lstat(os.path.join(dirpath, name)).st_ctime > epoch
                   for dirpath, dirnames, filenames in os.walk(path, onerror=fail) for name in dirnames + filenames)
    except OSError:
        return True


def worktree_status(path):
    """(未コミットの変更や未追跡のファイルがあるか, 一緒に削除される無視されたファイルのうち、作り直せる生成物でないもの) を返す。取得できなければ None"""
    code, out, _ = git(path, "status", "--porcelain", "--ignored", "-z")
    if code != 0:
        return None
    dirty, ignored = False, []
    for entry in out.split("\0"):
        if not entry:
            continue
        if entry.startswith("!! "):
            name = entry[3:].rstrip("/")
            if os.path.basename(name) not in ARTIFACT_NAMES or contains_repo(os.path.join(path, name)):
                ignored.append(name)
        else:
            dirty = True
    return dirty, ignored


def last_activity(workdir):
    """作業ツリーを最後に更新した時刻を返す。分からなければ None（そのときは、最近更新したものとして扱う）"""
    code, out, _ = git(workdir, "rev-parse", "--absolute-git-dir")
    if code != 0:
        return None
    times = []
    for name in ("index", "HEAD", "logs/HEAD"):
        try:
            times.append(os.lstat(os.path.join(out.strip(), name)).st_mtime)
        except OSError:
            pass
    code, out, _ = git(workdir, "log", "-1", "--format=%ct")
    if code == 0 and out.strip():
        times.append(int(out))
    code, out, _ = git(workdir, "status", "--porcelain", "--untracked-files=all", "-z")
    if code != 0:
        return None
    for entry in out.split("\0"):
        try:
            times.append(os.lstat(os.path.join(workdir, entry[3:])).st_mtime)
        except OSError:
            pass
    return max(times) if times else None


def is_stale(workdir, stale_days):
    activity = last_activity(workdir)
    return activity is not None and time.time() - activity > stale_days * 86400


def find_artifacts(workdir):
    found = []
    for dirpath, dirnames, filenames in os.walk(workdir):
        if dirpath != workdir and (".git" in dirnames or ".git" in filenames):
            dirnames[:] = []    # 別のリポジトリや worktree。それぞれ単独で調査する
            continue
        descend = []
        for name in dirnames:
            path = os.path.join(dirpath, name)
            if name in ARTIFACT_NAMES:
                found.append(path)
            elif name != ".git" and not os.path.islink(path):
                descend.append(name)
        dirnames[:] = descend if dirpath.count(os.sep) - workdir.count(os.sep) < ARTIFACT_DEPTH else []
    return found


def artifact_ok(workdir, path):
    """削除してよい生成物かを判定する。名前、場所、Git の扱いの条件をすべて満たすものだけを対象にする"""
    if os.path.basename(path) not in ARTIFACT_NAMES:
        return False
    if os.path.islink(path) or not os.path.isdir(path) or os.path.lexists(os.path.join(path, ".git")):
        return False
    if not os.path.realpath(path).startswith(os.path.realpath(workdir) + os.sep):
        return False
    if git(workdir, "check-ignore", "-q", path)[0] != 0:
        return False
    code, out, _ = git(workdir, "ls-files", "--", path)
    return code == 0 and not out.strip()


def scan_artifacts(workdir, stale_days, cwds):
    if not is_stale(workdir, stale_days) or is_busy(workdir, cwds):
        return [], []
    paths, notes = [], []
    for path in find_artifacts(workdir):
        if not artifact_ok(workdir, path):
            continue
        if contains_repo(path):
            notes.append(f"{short(path)}: 中に別のリポジトリがあるため、対象外にしました")
        else:
            paths.append(path)
    if not paths:
        return [], notes
    sizes = {path: du_kb(path) or 0 for path in paths}
    largest = sorted(paths, key=lambda path: -sizes[path])
    detail = [f"{human(sizes[path])}  {os.path.relpath(path, workdir)}" for path in largest[:3]]
    if len(paths) > 3:
        detail.append(f"ほか {len(paths) - 3} 個")
    title = f"{short(workdir)} の生成物（{days_ago(last_activity(workdir))} 日更新なし）"
    return [item("safe", "artifacts", title, {"workdir": workdir, "paths": paths},
                 size_kb=sum(sizes.values()), detail=detail)], notes


def scan_repo(repo, stale_days, cwds):
    items, notes = [], []
    branches, worktrees = list_branches(repo), list_worktrees(repo)
    if branches is None or worktrees is None:
        return items, [f"{short(repo)}: Git の情報を取得できなかったため、調査していません"]
    base, default = base_ref(repo)
    prs = None    # 必要になったときだけ GitHub に問い合わせる
    asked = False

    def merge_state(name, sha):
        """'merged'、マージされた PR、None（削除してよい根拠が無い）のいずれかを返す"""
        nonlocal prs, asked
        if base is None or name == default:
            return None
        if is_ancestor(repo, sha, base):
            return "merged"
        if name is None:
            return None
        if not asked:
            asked = True
            prs = merged_prs(repo)
            if prs is None:
                notes.append(f"{short(repo)}: GitHub に問い合わせできなかったため、squash merge されたブランチは調査していません")
        return (prs or {}).get((name, sha))

    kept, merged = 0, []
    for name, (sha, worktree) in sorted(branches.items()):
        if worktree or name == default:
            continue    # チェックアウトされているブランチは、worktree の側で扱う
        state = merge_state(name, sha)
        if state == "merged":
            merged.append({"branch": name, "sha": sha})
        elif state:
            items.append(item("confirm", "git-branch-squashed", f"{short(repo)} のブランチ {name}（PR はマージ済み）",
                              {"repo": repo, "branch": name, "sha": sha, "pr": state["number"]},
                              detail=[f"{state['url']} の先頭と同じコミット。git branch -D で削除します"]))
        else:
            kept += 1
    if merged:
        items.append(item("safe", "git-branches", f"{short(repo)} のマージ済みブランチ {len(merged)} 本",
                          {"repo": repo, "branches": merged}, detail=[", ".join(b["branch"] for b in merged)]))
    if kept:
        notes.append(f"{short(repo)}: マージ済みと確認できないブランチ {kept} 本は対象外にしました")

    if any(entry.get("prunable") for entry in worktrees[1:]):
        gone = [short(entry["path"]) for entry in worktrees[1:] if entry.get("prunable")]
        items.append(item("safe", "git-worktree-prune", f"{short(repo)} の実体が無い worktree の登録 {len(gone)} 件",
                          {"repo": repo}, detail=gone))
    for entry in worktrees[1:]:
        path = entry["path"]
        if entry.get("prunable") or entry.get("locked") or entry.get("bare") or not os.path.isdir(path):
            continue
        name = entry.get("branch", "").replace("refs/heads/", "", 1) or None
        state = merge_state(name, entry.get("HEAD", ""))
        checked = time.time()
        status = worktree_status(path)
        if not state or status is None or status[0] or is_busy(path, cwds):
            continue
        detail = [f"ブランチ {name}" if name else "detached HEAD"]
        if state != "merged":
            detail.append(f"{state['url']} の先頭と同じコミット。ブランチは git branch -D で削除します")
        if status[1]:
            detail.append("一緒に削除される、Git が無視しているファイル: " + ", ".join(status[1]))
        # 作成しただけでコミットの無い worktree も、先頭のコミットは既定のブランチに含まれる。マージされたとは限らない
        why = "未マージのコミットなし" if state == "merged" else "PR はマージ済み"
        items.append(item("confirm", "git-worktree", f"worktree {short(path)}（{why}、未コミットの変更なし）",
                          {"repo": repo, "path": path, "branch": name, "sha": entry.get("HEAD"), "checked": checked,
                           "pr": None if state == "merged" else state["number"]},
                          size_kb=du_kb(path), detail=detail))

    code, out, _ = git(repo, "stash", "list", "--format=%H%x00%ct%x00%gs")
    for line in out.splitlines() if code == 0 else []:
        sha, created, subject = line.split("\0", 2)
        if time.time() - int(created) > stale_days * 86400:
            stat = last_line(git(repo, "stash", "show", "--stat", sha)[1])
            items.append(item("confirm", "git-stash", f"{short(repo)} の stash（{days_ago(int(created))} 日前）: {subject}",
                              {"repo": repo, "sha": sha}, detail=[stat] if stat else []))

    for workdir in [repo] + [entry["path"] for entry in worktrees[1:] if os.path.isdir(entry["path"])]:
        artifacts, skipped = scan_artifacts(workdir, stale_days, cwds)
        items.extend(artifacts)
        notes.extend(skipped)
    return items, notes


# ---------- Docker ----------

def scan_docker():
    if not shutil.which("docker"):
        return [], []
    if run(["docker", "info", "--format", "{{.ServerVersion}}"], timeout=15)[0] != 0:
        return [], ["Docker: デーモンが起動していないため、調査していません（デーモンの起動もしていません）"]
    items = []
    _, out, _ = run(["docker", "system", "df", "--format", "{{json .}}"], timeout=120)
    for line in out.splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            continue
        reclaimable = row.get("Reclaimable", "")
        if row.get("Type") == "Build Cache" and parse_size_kb(reclaimable):
            items.append(item("safe", "docker-build-cache", "Docker の build cache（使われていない分）", {},
                              size_kb=parse_size_kb(reclaimable)))
    code, out, _ = run(["docker", "system", "df", "-v", "--format", "{{json .}}"], timeout=180)
    try:
        usage = json.loads(out) if code == 0 else None
    except ValueError:
        usage = None
    if usage is None:
        return items, ["Docker: 使用量の内訳を取得できなかったため、イメージ、コンテナ、volume は調査していません"]

    dangling = [image for image in usage.get("Images") or [] if image.get("Repository") == "<none>"
                and image.get("Containers") == "0"]
    if dangling:
        size = sum(parse_size_kb(image.get("UniqueSize")) or 0 for image in dangling)
        items.append(item("safe", "docker-dangling-images", f"Docker の dangling image {len(dangling)} 個", {}, size_kb=size))
    for image in usage.get("Images") or []:
        if image.get("Containers") == "0" and "<none>" not in (image.get("Repository"), image.get("Tag")):
            ref = f"{image['Repository']}:{image['Tag']}"
            items.append(item("confirm", "docker-image", f"どのコンテナも使っていないイメージ {ref}", {"ref": ref},
                              size_kb=parse_size_kb(image.get("UniqueSize"))))
    for container in usage.get("Containers") or []:
        if container.get("State") in STOPPED:
            items.append(item("confirm", "docker-container",
                              f"停止しているコンテナ {container.get('Names')}（{container.get('Image')}、{container.get('Status')}）",
                              {"id": container["ID"]}, size_kb=parse_size_kb(container.get("Size"))))
    for volume in usage.get("Volumes") or []:
        if volume.get("Links") == "0":
            items.append(item("confirm", "docker-volume", f"どのコンテナも使っていない volume {volume['Name']}",
                              {"name": volume["Name"]}, size_kb=parse_size_kb(volume.get("Size"))))
    _, out, _ = run(["docker", "network", "ls", "-f", "dangling=true", "--format", "{{.Name}}"])
    networks = out.split()
    if networks:
        items.append(item("safe", "docker-networks", f"Docker の使われていない network {len(networks)} 個", {},
                          detail=[", ".join(networks[:10])]))
    return items, []


# ---------- パッケージマネージャー ----------

def scan_caches():
    items = []
    if shutil.which("brew"):
        _, out, _ = run(["brew", "cleanup", "-n"], timeout=180)
        count = sum(1 for line in out.splitlines() if line.startswith("Would remove:"))
        if count:
            match = re.search(r"free approximately ([\d.,]+\s*\w+)", out)
            items.append(item("safe", "brew-cleanup", f"Homebrew の古いバージョンとキャッシュ {count} 件", {},
                              size_text=match.group(1) if match else None))
        _, out, _ = run(["brew", "autoremove", "-n"], timeout=180)
        names = [line.strip() for line in out.splitlines() if line.strip() and not line.startswith("==>")]
        if names:
            items.append(item("confirm", "brew-autoremove", f"Homebrew の依存関係としてインストールされ、現在は不要な formula {len(names)} 個",
                              {}, detail=[", ".join(names)]))
    for kind, command, where, sub, _, label, partial in DIR_CACHES:
        if not shutil.which(command):
            continue
        code, out, _ = run([command, *where])
        path = os.path.join(out.strip(), sub) if sub else out.strip()
        if code == 0 and os.path.isabs(path) and os.path.isdir(path):
            title = f"{label}（削除されるのは使われていない分だけ）" if partial else label
            items.append(item("safe", kind, f"{title} {short(path)}", {}, size_kb=du_kb(path), upper=partial))
    return items


# ---------- scan ----------

def cmd_scan(args):
    roots = args.root or [str(Path.home() / "Workspace")]
    cwds = process_cwds()
    items, notes = [], []
    if cwds is None:
        notes.append("実行中のプロセスを取得できなかったため、生成物と worktree は対象外にしました")
    with ThreadPoolExecutor(max_workers=8) as pool:
        docker, caches = pool.submit(scan_docker), pool.submit(scan_caches)
        for repo_items, repo_notes in pool.map(lambda repo: scan_repo(repo, args.stale_days, cwds), find_repos(roots)):
            items.extend(repo_items)
            notes.extend(repo_notes)
        items.extend(docker.result()[0])
        notes.extend(docker.result()[1])
        items.extend(caches.result())

    items.sort(key=lambda entry: (entry["tier"] != "safe", -(entry["size_kb"] or 0), entry["title"]))
    counters = {"safe": 0, "confirm": 0}
    for entry in items:
        counters[entry["tier"]] += 1
        entry["id"] = ("a" if entry["tier"] == "safe" else "c") + str(counters[entry["tier"]])

    PLAN_PATH.parent.mkdir(parents=True, exist_ok=True)
    PLAN_PATH.write_text(json.dumps({"created": time.time(), "stale_days": args.stale_days, "items": items},
                                    ensure_ascii=False, indent=1))

    free = shutil.disk_usage(Path.home())
    print(f"空き {human(free.free // 1024)} / 全体 {human(free.total // 1024)}（調査した場所: {', '.join(short(r) for r in roots)}）")
    for tier, heading in (("safe", "そのまま削除できるもの（作り直せる）"), ("confirm", "確認が必要なもの（元に戻せない、または再インストールや再取得が必要）")):
        entries = [entry for entry in items if entry["tier"] == tier]
        total = sum(entry["size_kb"] or 0 for entry in entries if not entry["size_upper"])
        print(f"\n## {heading}: {len(entries)} 件、サイズが分かる項目の合計 {human(total)}（≤ の付く項目は含みません）")
        for entry in entries:
            size = human(entry["size_kb"]) if entry["size_kb"] is not None else (entry["size_text"] or "-")
            size = f"≤ {size}" if entry["size_upper"] else size
            print(f"{entry['id']:>4}  {size:>9}  {entry['title']}")
            for line in entry["detail"]:
                print(f"{'':17}{line}")
    if notes:
        print("\n## 調査しなかったもの、対象外にしたもの")
        for note in sorted(notes):
            print(f"- {note}")
    print(f"\n計画: {PLAN_PATH}（{PLAN_TTL // 60} 分間有効です。まだ何も削除していません）")
    return 0


# ---------- apply ----------
# それぞれ (削除したか, 本人に見せる 1 行) を返す

def delete_branch(repo, name, sha, force):
    code, out, err = git(repo, "branch", "-D" if force else "-d", name)
    if code == 0:
        return True, f"ブランチ {name} を削除しました（元に戻すには git branch {name} {sha[:12]}）"
    return False, f"ブランチ {name} は git が削除を拒否しました: {last_line(err or out)}"


def apply_branches(data, ctx):
    repo = data["repo"]
    current = list_branches(repo) or {}
    base, default = base_ref(repo)
    results = []
    for entry in data["branches"]:
        name, sha = entry["branch"], entry["sha"]
        now = current.get(name)
        if now is None or now[0] != sha or now[1] or name == default or base is None:
            results.append((False, f"ブランチ {name} は調査後に変更されたため、削除しませんでした"))
        elif not is_ancestor(repo, sha, base):
            results.append((False, f"ブランチ {name} はマージ済みと確認できなかったため、削除しませんでした"))
        else:
            results.append(delete_branch(repo, name, sha, force=False))
    return all(done for done, _ in results), f"{short(repo)}\n" + "\n".join(f"      {message}" for _, message in results)


def apply_branch_squashed(data, ctx):
    repo, name, sha = data["repo"], data["branch"], data["sha"]
    current = (list_branches(repo) or {}).get(name)
    if current is None or current[0] != sha or current[1] or name == base_ref(repo)[1]:
        return False, f"ブランチ {name} は調査後に変更されたため、削除しませんでした"
    if not pr_still_merged(repo, data["pr"], sha):
        return False, f"ブランチ {name} は、PR がマージ済みで先頭のコミットが同じだと確認できなかったため、削除しませんでした"
    return delete_branch(repo, name, sha, force=True)


def apply_worktree_prune(data, ctx):
    code, out, err = git(data["repo"], "worktree", "prune", "--verbose")
    return code == 0, f"{short(data['repo'])}: 実体が無い worktree の登録を削除しました" if code == 0 else last_line(err or out)


def apply_worktree(data, ctx):
    repo, path, name, sha = data["repo"], data["path"], data["branch"], data["sha"]
    entry = next((e for e in (list_worktrees(repo) or [])[1:] if e["path"] == path), None)
    base, default = base_ref(repo)
    if entry is None or entry.get("HEAD") != sha or entry.get("locked") or entry.get("prunable") \
            or entry.get("branch", "").replace("refs/heads/", "", 1) != (name or "") or name == default or base is None:
        return False, f"worktree {short(path)} は調査後に変更されたため、削除しませんでした"
    status = worktree_status(path)
    if status is None or status[0]:
        return False, f"worktree {short(path)} に未コミットか未追跡のファイルがあるため、削除しませんでした"
    if any(changed_since(os.path.join(path, name), data["checked"]) for name in status[1]):
        return False, f"worktree {short(path)} の、Git が無視しているファイルが調査後に変更されたため、削除しませんでした"
    if is_busy(path, ctx["cwds"]):
        return False, f"worktree {short(path)} で実行中のプロセスがあるため、削除しませんでした"
    merged = is_ancestor(repo, sha, base)
    if not merged and not (data.get("pr") and pr_still_merged(repo, data["pr"], sha)):
        return False, f"worktree {short(path)} のブランチがマージ済みと確認できなかったため、worktree を削除しませんでした"
    code, out, err = git(repo, "worktree", "remove", path)
    if code != 0:
        return False, f"worktree {short(path)} は git が削除を拒否しました: {last_line(err or out)}"
    message = f"worktree {short(path)} を削除しました"
    if name:
        message += "。" + delete_branch(repo, name, sha, force=not merged)[1]
    return True, message


def apply_stash(data, ctx):
    repo, sha = data["repo"], data["sha"]
    code, out, _ = git(repo, "stash", "list", "--format=%H")
    stashes = out.split() if code == 0 else []
    if sha not in stashes:
        return False, f"{short(repo)} の stash {sha[:12]} は既にありません"
    code, out, err = git(repo, "stash", "drop", f"stash@{{{stashes.index(sha)}}}")
    if code != 0:
        return False, f"stash は git が削除を拒否しました: {last_line(err or out)}"
    return True, f"{short(repo)} の stash を削除しました（しばらくは git -C {short(repo)} stash apply {sha[:12]} で元に戻せます）"


def apply_artifacts(data, ctx):
    workdir = data["workdir"]
    if not is_stale(workdir, ctx["stale_days"]):
        return False, f"{short(workdir)} は調査後に更新されたため、生成物を削除しませんでした"
    if is_busy(workdir, ctx["cwds"]):
        return False, f"{short(workdir)} で実行中のプロセスがあるため、生成物を削除しませんでした"
    removed, kept = [], []
    for path in data["paths"]:
        if not artifact_ok(workdir, path) or contains_repo(path):
            kept.append(path)
            continue
        try:
            shutil.rmtree(path)
            removed.append(path)
        except OSError:
            kept.append(path)
    message = f"{short(workdir)} の生成物を {len(removed)} 個削除しました"
    if kept:
        message += "。条件を満たさなくなったか、削除に失敗したため残したもの: " + ", ".join(short(path) for path in kept)
    return bool(removed) and not kept, message


def command(*cmd, label, timeout=1800):
    def handler(data, ctx):
        code, out, err = run(cmd, timeout=timeout)
        return code == 0, f"{label}: {last_line(out) or '完了しました'}" if code == 0 else f"{label}: 失敗しました（{last_line(err or out)}）"
    return handler


def apply_container(data, ctx):
    code, out, _ = run(["docker", "inspect", "-f", "{{.State.Status}}", data["id"]])
    if code != 0 or out.strip() not in STOPPED:
        return False, f"コンテナ {data['id']} は停止していると確認できなかったため、削除しませんでした"
    code, out, err = run(["docker", "rm", data["id"]])
    return code == 0, f"コンテナ {data['id']} を削除しました" if code == 0 else f"コンテナ {data['id']}: {last_line(err or out)}"


def apply_volume(data, ctx):
    code, out, err = run(["docker", "volume", "rm", data["name"]])
    return code == 0, f"volume {data['name']} を削除しました" if code == 0 else f"volume {data['name']}: {last_line(err or out)}"


def apply_image(data, ctx):
    code, out, err = run(["docker", "image", "rm", data["ref"]], timeout=300)
    return code == 0, f"イメージ {data['ref']} を削除しました" if code == 0 else f"イメージ {data['ref']}: {last_line(err or out)}"


APPLY = {
    "git-branches": apply_branches,
    "git-branch-squashed": apply_branch_squashed,
    "git-worktree-prune": apply_worktree_prune,
    "git-worktree": apply_worktree,
    "git-stash": apply_stash,
    "artifacts": apply_artifacts,
    "docker-dangling-images": command("docker", "image", "prune", "-f", label="Docker の dangling image"),
    "docker-build-cache": command("docker", "builder", "prune", "-f", label="Docker の build cache"),
    "docker-networks": command("docker", "network", "prune", "-f", label="Docker の network"),
    "docker-container": apply_container,
    "docker-volume": apply_volume,
    "docker-image": apply_image,
    "brew-cleanup": command("brew", "cleanup", label="Homebrew"),
    "brew-autoremove": command("brew", "autoremove", label="Homebrew の不要な formula"),
    **{kind: command(tool, *clean, label=label) for kind, tool, _, _, clean, label, _ in DIR_CACHES},
}


def refuse(message):
    print(f"何も削除していません: {message}", file=sys.stderr)
    return 2


def cmd_apply(args):
    try:
        plan = json.loads(PLAN_PATH.read_text())
    except (OSError, ValueError):
        return refuse("計画がありません。先に scan を実行してください")
    if time.time() - plan["created"] > PLAN_TTL:
        return refuse("計画の有効期間が過ぎています。scan を再実行して、一覧をもう一度本人に見せてください")
    known = {entry["id"]: entry for entry in plan["items"]}
    unknown = [wanted for wanted in args.ids if wanted not in known or known[wanted]["kind"] not in APPLY]
    if unknown:
        return refuse(f"計画に無い番号です: {', '.join(unknown)}")
    tier = "confirm" if args.confirmed else "safe"
    wrong = [wanted for wanted in args.ids if known[wanted]["tier"] != tier]
    if wrong and args.confirmed:
        return refuse(f"--confirmed は確認が必要な項目（c）だけに使ってください: {', '.join(wrong)}")
    if wrong:
        return refuse(f"確認が必要な項目は、本人が番号を挙げて承認してから --confirmed で渡してください: {', '.join(wrong)}")

    before = shutil.disk_usage(Path.home()).free
    ctx = {"cwds": process_cwds(), "stale_days": plan["stale_days"]}
    failed = 0
    for wanted in dict.fromkeys(args.ids):
        entry = known[wanted]
        done, message = APPLY[entry["kind"]](entry["data"], ctx)
        failed += not done
        print(f"{'✓' if done else '×'} {wanted}  {message}")
    after = shutil.disk_usage(Path.home()).free
    print(f"\n空き {human(before // 1024)} → {human(after // 1024)}（{human(max(after - before, 0) // 1024)} 増えました）")
    return 1 if failed else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)
    scan = sub.add_parser("scan")
    scan.add_argument("--root", action="append", help="リポジトリを探す場所（既定は ~/Workspace）")
    scan.add_argument("--stale-days", type=int, default=STALE_DAYS)
    scan.set_defaults(func=cmd_scan)
    apply = sub.add_parser("apply")
    apply.add_argument("--confirmed", action="store_true")
    apply.add_argument("ids", nargs="+")
    apply.set_defaults(func=cmd_apply)
    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
