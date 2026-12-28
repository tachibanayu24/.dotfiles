#!/usr/bin/env python3
"""local-cleanup スキルのスクリプトを、一時ディレクトリの中のリポジトリとスタブのコマンドでテストする。

    python3 scripts/test-local-cleanup.py
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "agents/skills/local-cleanup/scripts/cleanup.py"
OLD = "2020-01-01T00:00:00"
OLD_EPOCH = 1577836800

STUBS = {
    "docker": """#!/bin/sh
echo "$*" >> "$STUB_DATA/docker.log"
[ -e "$STUB_DATA/docker-up" ] || exit 1
case "$*" in
    info*) echo 29.0 ;;
    "system df --format {{json .}}") cat "$STUB_DATA/df" ;;
    "system df -v --format {{json .}}") cat "$STUB_DATA/dfv" ;;
    "network ls"*) echo stale_default ;;
    inspect*) cat "$STUB_DATA/state" ;;
    *) echo done ;;
esac
""",
    "gh": """#!/bin/sh
case "$1 $2" in
    "pr list") [ -e "$STUB_DATA/gh-prs" ] && cat "$STUB_DATA/gh-prs" || exit 1 ;;
    "pr view") [ -e "$STUB_DATA/gh-view" ] && cat "$STUB_DATA/gh-view" || exit 1 ;;
    *) exit 1 ;;
esac
""",
    "brew": """#!/bin/sh
echo "$*" >> "$STUB_DATA/brew.log"
case "$*" in
    "cleanup -n") printf 'Would remove: /x/a (1 files, 1MB)\\nWould remove: /x/b (2 files, 2MB)\\n==> This operation would free approximately 333.1MB of disk space.\\n' ;;
    "autoremove -n") printf '==> Would autoremove 2 unneeded formulae:\\nfoo\\nbar\\n' ;;
esac
""",
}


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(os.path.realpath(tempfile.mkdtemp()))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.root = self.tmp / "root"
        self.home = self.tmp / "home"
        self.data = self.tmp / "data"
        self.stub = self.tmp / "stub"
        for d in (self.root, self.home, self.data, self.stub):
            d.mkdir()
        self.env = {
            "HOME": str(self.home),
            "PATH": f"{self.stub}:/usr/bin:/bin:/usr/sbin:/sbin",
            "STUB_DATA": str(self.data),
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
            "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com",
        }
        self.add_stub("docker")
        self.add_stub("gh")
        # macOS 標準の pip3 は起動に数秒かかるので、インストールされていないものとして扱わせる
        (self.stub / "pip3").write_text("#!/bin/sh\nexit 1\n")
        (self.stub / "pip3").chmod(0o755)

    def add_stub(self, name):
        path = self.stub / name
        path.write_text(STUBS[name])
        path.chmod(0o755)

    def git(self, cwd, *args, date=None):
        env = dict(self.env)
        if date:
            env["GIT_AUTHOR_DATE"] = env["GIT_COMMITTER_DATE"] = date
        return subprocess.run(["git", *args], cwd=cwd, env=env, check=True, capture_output=True, text=True).stdout.strip()

    def repo(self, name="repo", date=None):
        path = self.root / name
        path.mkdir(parents=True)
        self.git(path, "init", "-q", "-b", "main")
        (path / ".gitignore").write_text("node_modules\n.next\n.venv\n.env\nignored-dist/\n")
        (path / "a.txt").write_text("a\n")
        self.git(path, "add", ".")
        self.git(path, "commit", "-q", "-m", "init", date=date)
        return path

    def branch(self, repo, name, merged, date=None):
        self.git(repo, "checkout", "-q", "-b", name)
        (repo / f"{name}.txt").write_text(name)
        self.git(repo, "add", ".")
        self.git(repo, "commit", "-q", "-m", name, date=date)
        self.git(repo, "checkout", "-q", "main")
        if merged:
            self.git(repo, "merge", "-q", "--no-ff", "-m", f"merge {name}", name, date=date)
        return self.git(repo, "rev-parse", name)

    def age(self, repo):
        """リポジトリを、長く更新していない状態にする"""
        for path in [repo, *repo.rglob("*")]:
            if not path.is_symlink():
                os.utime(path, (OLD_EPOCH, OLD_EPOCH))

    def run_cleanup(self, *args, cwd=None):
        return subprocess.run([sys.executable, str(SCRIPT), *args], env=self.env, cwd=cwd or self.tmp,
                              capture_output=True, text=True)

    def scan(self, *args):
        result = self.run_cleanup("scan", "--root", str(self.root), *args)
        self.assertEqual(result.returncode, 0, result.stderr)
        plan = json.loads((self.home / ".cache/local-cleanup/plan.json").read_text())
        return plan["items"], result.stdout

    def items(self, kind, *args):
        return [i for i in self.scan(*args)[0] if i["kind"] == kind]

    def branches(self, repo):
        return self.git(repo, "branch", "--format=%(refname:short)").split()


class GitBranches(Case):
    def test_merged_branch_is_offered_and_deleted(self):
        repo = self.repo()
        self.branch(repo, "done", merged=True)
        self.branch(repo, "wip", merged=False)
        self.branch(repo, "also", merged=True)
        found = self.items("git-branches")
        self.assertEqual(len(found), 1)
        self.assertEqual([b["branch"] for b in found[0]["data"]["branches"]], ["also", "done"])
        self.assertEqual(found[0]["tier"], "safe")
        # 調査だけでは何も削除されない
        self.assertEqual(sorted(self.branches(repo)), ["also", "done", "main", "wip"])
        result = self.run_cleanup("apply", found[0]["id"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(sorted(self.branches(repo)), ["main", "wip"])

    def test_checked_out_branch_is_never_offered(self):
        repo = self.repo()
        self.branch(repo, "done", merged=True)
        self.git(repo, "checkout", "-q", "done")
        self.assertEqual(self.items("git-branches"), [])

    def test_branch_that_moved_after_scan_is_kept(self):
        repo = self.repo()
        self.branch(repo, "done", merged=True)
        self.branch(repo, "also", merged=True)
        item = self.items("git-branches")[0]
        self.git(repo, "checkout", "-q", "done")
        (repo / "more.txt").write_text("more")
        self.git(repo, "add", ".")
        self.git(repo, "commit", "-q", "-m", "more")
        self.git(repo, "checkout", "-q", "main")
        result = self.run_cleanup("apply", item["id"])
        self.assertEqual(result.returncode, 1)
        # 更新されたブランチだけを残し、ほかは削除する
        self.assertEqual(sorted(self.branches(repo)), ["done", "main"])

    def test_squash_merged_branch_needs_confirmation(self):
        repo = self.repo()
        self.git(repo, "remote", "add", "origin", "https://github.com/example/example.git")
        sha = self.branch(repo, "squashed", merged=False)
        self.branch(repo, "ahead", merged=False)
        pr = {"number": 7, "headRefName": "squashed", "headRefOid": sha, "url": "https://example.com/7"}
        # ahead は、マージされた PR より手元が先に進んでいる
        stale = {"number": 8, "headRefName": "ahead", "headRefOid": "0" * 40, "url": "https://example.com/8"}
        (self.data / "gh-prs").write_text(json.dumps([pr, stale]))
        (self.data / "gh-view").write_text(json.dumps({"state": "MERGED", "headRefOid": sha}))
        found = self.items("git-branch-squashed")
        self.assertEqual([i["data"]["branch"] for i in found], ["squashed"])
        self.assertEqual(found[0]["tier"], "confirm")
        # 確認が必要な項目は、--confirmed を付けないと削除されない
        result = self.run_cleanup("apply", found[0]["id"])
        self.assertEqual(result.returncode, 2)
        self.assertIn("squashed", self.branches(repo))
        result = self.run_cleanup("apply", "--confirmed", found[0]["id"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(sorted(self.branches(repo)), ["ahead", "main"])

    def test_squash_merged_branch_is_kept_when_pr_no_longer_matches(self):
        repo = self.repo()
        self.git(repo, "remote", "add", "origin", "https://github.com/example/example.git")
        sha = self.branch(repo, "squashed", merged=False)
        (self.data / "gh-prs").write_text(json.dumps(
            [{"number": 7, "headRefName": "squashed", "headRefOid": sha, "url": "u"}]))
        item = self.items("git-branch-squashed")[0]
        (self.data / "gh-view").write_text(json.dumps({"state": "OPEN", "headRefOid": sha}))
        self.assertEqual(self.run_cleanup("apply", "--confirmed", item["id"]).returncode, 1)
        self.assertIn("squashed", self.branches(repo))


class GitWorktreesAndStashes(Case):
    def test_only_clean_merged_worktree_is_offered(self):
        repo = self.repo()
        self.branch(repo, "done", merged=True)
        self.branch(repo, "dirty", merged=True)
        self.branch(repo, "wip", merged=False)
        trees = self.tmp / "root" / "trees"
        for name in ("done", "dirty", "wip"):
            self.git(repo, "worktree", "add", "-q", str(trees / name), name)
        (trees / "dirty" / "note.txt").write_text("not committed")
        (trees / "done" / ".env").write_text("SECRET=1")
        found = self.items("git-worktree")
        self.assertEqual([i["data"]["branch"] for i in found], ["done"])
        self.assertEqual(found[0]["tier"], "confirm")
        # 一緒に削除される、Git が無視しているファイルを表示する
        self.assertIn(".env", "\n".join(found[0]["detail"]))
        self.assertEqual(self.run_cleanup("apply", found[0]["id"]).returncode, 2)
        result = self.run_cleanup("apply", "--confirmed", found[0]["id"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((trees / "done").exists())
        self.assertTrue((trees / "dirty" / "note.txt").exists())
        self.assertTrue((trees / "wip").exists())
        self.assertEqual(sorted(self.branches(repo)), ["dirty", "main", "wip"])

    def test_worktree_changed_after_scan_is_kept(self):
        repo = self.repo()
        self.branch(repo, "done", merged=True)
        tree = self.root / "trees" / "done"
        self.git(repo, "worktree", "add", "-q", str(tree), "done")
        item = self.items("git-worktree")[0]
        (tree / "note.txt").write_text("written after scan")
        self.assertEqual(self.run_cleanup("apply", "--confirmed", item["id"]).returncode, 1)
        self.assertTrue((tree / "note.txt").exists())

    def test_every_ignored_file_is_listed(self):
        repo = self.repo()
        self.branch(repo, "done", merged=True)
        tree = self.root / "trees" / "done"
        self.git(repo, "worktree", "add", "-q", str(tree), "done")
        nested = tree / ".venv" / "src" / "pkg"          # 生成物の中にある別のリポジトリ
        nested.mkdir(parents=True)
        self.git(nested, "init", "-q")
        (nested / "work.py").write_text("not committed")
        (tree / "node_modules").mkdir()
        (tree / "node_modules" / "x").write_text("x")
        names = [f"d{n}/.env" for n in range(12)]
        for name in names:
            (tree / name).parent.mkdir()
            (tree / name).write_text("SECRET=1")
            (tree / name).with_name(".gitignore").write_text("*\n")
        detail = "\n".join(self.items("git-worktree")[0]["detail"])
        for n in range(12):
            self.assertIn(f"d{n}", detail)
        self.assertIn(".venv", detail)
        self.assertNotIn("node_modules", detail)

    def test_ignored_file_written_after_scan_keeps_worktree(self):
        for change in ("new file", "new file in ignored directory", "edited file"):
            with self.subTest(change):
                name = change.replace(" ", "-")
                repo = self.repo(name)
                self.branch(repo, "done", merged=True)
                tree = self.root / "trees" / name
                self.git(repo, "worktree", "add", "-q", str(tree), "done")
                (tree / "ignored-dist").mkdir()
                (tree / "ignored-dist" / "old").write_text("old")
                item = next(i for i in self.items("git-worktree") if i["data"]["path"] == str(tree))
                written = {"new file": tree / ".env", "new file in ignored directory": tree / "ignored-dist" / "new",
                           "edited file": tree / "ignored-dist" / "old"}[change]
                written.write_text("written after scan")
                result = self.run_cleanup("apply", "--confirmed", item["id"])
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertEqual(written.read_text(), "written after scan")

    def test_worktree_without_commits_is_not_called_merged(self):
        repo = self.repo()
        self.git(repo, "worktree", "add", "-q", "-b", "fresh", str(self.root / "trees" / "fresh"))
        title = self.items("git-worktree")[0]["title"]
        self.assertNotIn("マージ済み", title)
        self.assertIn("未マージのコミットなし", title)

    def test_missing_worktree_is_pruned(self):
        repo = self.repo()
        self.branch(repo, "gone", merged=False)
        tree = self.root / "trees" / "gone"
        self.git(repo, "worktree", "add", "-q", str(tree), "gone")
        shutil.rmtree(tree)
        found = self.items("git-worktree-prune")
        self.assertEqual(len(found), 1)
        self.assertEqual(found[0]["tier"], "safe")
        self.assertEqual(self.run_cleanup("apply", found[0]["id"]).returncode, 0)
        self.assertNotIn("gone", self.git(repo, "worktree", "list"))
        self.assertIn("gone", self.branches(repo))

    def test_old_stash_is_dropped_by_commit_not_by_position(self):
        repo = self.repo()
        (repo / "a.txt").write_text("old change\n")
        self.git(repo, "stash", "push", "-q", "-m", "old one", date=OLD)
        (repo / "a.txt").write_text("recent change\n")
        self.git(repo, "stash", "push", "-q", "-m", "recent one")
        found = self.items("git-stash")
        self.assertEqual(len(found), 1)
        self.assertEqual(found[0]["tier"], "confirm")
        self.assertIn("old one", found[0]["title"] + "\n".join(found[0]["detail"]))
        # 調査後に stash が増えて、番号がずれる
        (repo / "a.txt").write_text("newest change\n")
        self.git(repo, "stash", "push", "-q", "-m", "newest one")
        result = self.run_cleanup("apply", "--confirmed", found[0]["id"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        remaining = self.git(repo, "stash", "list")
        self.assertNotIn("old one", remaining)
        self.assertIn("recent one", remaining)
        self.assertIn("newest one", remaining)


class Artifacts(Case):
    def stale_repo(self, name="stale"):
        repo = self.repo(name, date=OLD)
        (repo / "node_modules" / "pkg").mkdir(parents=True)
        (repo / "node_modules" / "pkg" / "index.js").write_text("x" * 5000)
        return repo

    def test_only_ignored_untracked_artifacts_of_stale_repo_are_removed(self):
        repo = self.stale_repo()
        (repo / "packages" / "web" / ".next").mkdir(parents=True)       # 入れ子の生成物
        (repo / "packages" / "web" / ".next" / "x").write_text("x")
        (repo / "target").mkdir()                                        # Git が無視していない（未追跡）
        (repo / "target" / "keep").write_text("keep")
        (repo / "dist").mkdir()                                          # Git が追跡している
        (repo / "dist" / "tracked.js").write_text("tracked")
        self.git(repo, "add", "dist")
        self.git(repo, "commit", "-q", "-m", "tracked", date=OLD)
        outside = self.tmp / "outside"
        outside.mkdir()
        (outside / "precious").write_text("precious")
        (repo / ".venv").symlink_to(outside)                             # リポジトリの外を指すリンク
        (repo / ".env").write_text("SECRET=1")                           # 無視されているが生成物ではない
        self.age(repo)

        fresh = self.repo("fresh")
        (fresh / "node_modules").mkdir()
        (fresh / "node_modules" / "x").write_text("x")

        found = self.items("artifacts")
        self.assertEqual(len(found), 1)
        self.assertEqual(found[0]["tier"], "safe")
        self.assertEqual(sorted(found[0]["data"]["paths"]),
                         sorted([str(repo / "node_modules"), str(repo / "packages/web/.next")]))
        self.assertTrue((repo / "node_modules").exists())
        result = self.run_cleanup("apply", found[0]["id"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((repo / "node_modules").exists())
        self.assertFalse((repo / "packages/web/.next").exists())
        self.assertTrue((repo / "target/keep").exists())
        self.assertTrue((repo / "dist/tracked.js").exists())
        self.assertTrue((repo / ".env").exists())
        self.assertTrue((outside / "precious").exists())
        self.assertTrue((fresh / "node_modules/x").exists())

    def test_artifact_containing_another_repo_is_kept(self):
        repo = self.stale_repo()
        nested = repo / ".venv" / "src" / "pkg"          # pip install -e git+… が作るリポジトリ
        nested.mkdir(parents=True)
        self.git(nested, "init", "-q")
        (nested / "work.py").write_text("not committed")
        self.age(repo)
        items, out = self.scan()
        found = [i for i in items if i["kind"] == "artifacts"]
        self.assertEqual(found[0]["data"]["paths"], [str(repo / "node_modules")])
        self.assertIn(".venv", out.split("## 調査しなかったもの")[1])
        # 調査のあとに、生成物の中に別のリポジトリが作られた
        inner = repo / "node_modules" / "pkg"
        self.git(inner, "init", "-q")
        self.age(repo)
        self.assertEqual(self.run_cleanup("apply", found[0]["id"]).returncode, 1)
        self.assertTrue((inner / "index.js").exists())
        self.assertTrue((nested / "work.py").exists())

    def test_repo_with_running_process_is_skipped(self):
        repo = self.stale_repo()
        self.age(repo)
        proc = subprocess.Popen(["/bin/sleep", "60"], cwd=repo / "node_modules")
        self.addCleanup(proc.wait)
        self.addCleanup(proc.kill)
        time.sleep(0.3)
        self.assertEqual(self.items("artifacts"), [])

    def test_repo_touched_after_scan_is_kept(self):
        repo = self.stale_repo()
        self.age(repo)
        item = self.items("artifacts")[0]
        (repo / "a.txt").write_text("edited after scan\n")
        self.assertEqual(self.run_cleanup("apply", item["id"]).returncode, 1)
        self.assertTrue((repo / "node_modules").exists())

    def test_path_swapped_for_symlink_after_scan_is_kept(self):
        repo = self.stale_repo()
        self.age(repo)
        item = self.items("artifacts")[0]
        outside = self.tmp / "outside"
        outside.mkdir()
        (outside / "precious").write_text("precious")
        shutil.rmtree(repo / "node_modules")
        (repo / "node_modules").symlink_to(outside)
        self.age(repo)
        self.run_cleanup("apply", item["id"])
        self.assertTrue((outside / "precious").exists())

    def test_scan_changes_nothing(self):
        repo = self.stale_repo()
        self.branch(repo, "done", merged=True, date=OLD)
        self.age(repo)

        def snapshot():
            return sorted((str(p), p.lstat().st_mtime_ns) for p in self.root.rglob("*"))

        before = snapshot()
        self.scan()
        self.assertEqual(before, snapshot())


class Plan(Case):
    def test_unknown_id_and_old_plan_are_refused(self):
        repo = self.repo()
        self.branch(repo, "done", merged=True)
        self.branch(repo, "also", merged=True)
        found = self.items("git-branches")
        # 計画に無い番号が 1 つでも含まれていたら、何も削除しない
        self.assertEqual(self.run_cleanup("apply", found[0]["id"], "zz9").returncode, 2)
        self.assertEqual(sorted(self.branches(repo)), ["also", "done", "main"])
        plan_path = self.home / ".cache/local-cleanup/plan.json"
        plan = json.loads(plan_path.read_text())
        plan["created"] -= 3600
        plan_path.write_text(json.dumps(plan))
        self.assertEqual(self.run_cleanup("apply", found[0]["id"]).returncode, 2)
        self.assertEqual(sorted(self.branches(repo)), ["also", "done", "main"])

    def test_plan_cannot_inject_commands_or_paths(self):
        repo = self.repo("stale", date=OLD)
        (repo / "node_modules").mkdir()
        (repo / "node_modules" / "x").write_text("x")
        self.age(repo)
        item = self.items("artifacts")[0]
        precious = self.tmp / "precious"
        precious.mkdir()
        (precious / "file").write_text("precious")
        (repo / "ignored-dist").mkdir()     # Git は無視しているが、削除の対象となる名前ではない
        (repo / "ignored-dist" / "file").write_text("precious")
        self.age(repo)
        plan_path = self.home / ".cache/local-cleanup/plan.json"
        plan = json.loads(plan_path.read_text())
        for entry in plan["items"]:
            if entry["id"] == item["id"]:
                entry["data"]["paths"] = [str(precious), str(repo / "a.txt"), str(repo), str(repo / "ignored-dist")]
        plan_path.write_text(json.dumps(plan))
        self.run_cleanup("apply", item["id"])
        self.assertTrue((precious / "file").exists())
        self.assertTrue((repo / "a.txt").exists())
        self.assertTrue((repo / "ignored-dist" / "file").exists())


class Tools(Case):
    def docker_log(self):
        return (self.data / "docker.log").read_text().splitlines()

    def test_docker_daemon_down_is_reported_and_not_started(self):
        items, out = self.scan()
        self.assertEqual([i for i in items if i["kind"].startswith("docker")], [])
        self.assertIn("Docker", out)
        self.assertEqual(self.docker_log(), ["info --format {{.ServerVersion}}"])

    def test_docker_items_and_commands(self):
        (self.data / "docker-up").write_text("")
        (self.data / "df").write_text(
            '{"Reclaimable":"27.81GB (64%)","Size":"43GB","Type":"Images"}\n'
            '{"Reclaimable":"5.19GB","Size":"12.77GB","Type":"Build Cache"}\n')
        (self.data / "dfv").write_text(json.dumps({
            "Images": [
                {"Containers": "0", "ID": "sha256:aaa", "Repository": "<none>", "Tag": "<none>", "UniqueSize": "100MB", "Size": "100MB"},
                {"Containers": "0", "ID": "sha256:bbb", "Repository": "app", "Tag": "v1", "UniqueSize": "433.3MB", "Size": "433MB"},
                {"Containers": "2", "ID": "sha256:ccc", "Repository": "postgres", "Tag": "18", "UniqueSize": "1GB", "Size": "1GB"},
            ],
            "Containers": [
                {"ID": "c0ffee", "Names": "old-db", "Image": "postgres:18", "State": "exited", "Status": "Exited (0) 2 days ago", "Size": "405.5kB"},
                {"ID": "decade", "Names": "live-db", "Image": "postgres:18", "State": "running", "Status": "Up 2 hours", "Size": "1MB"},
            ],
            "Volumes": [
                {"Name": "orphan", "Links": "0", "Size": "378.2MB"},
                {"Name": "used", "Links": "1", "Size": "3GB"},
            ],
        }))
        items, _ = self.scan()
        by_kind = {}
        for item in items:
            by_kind.setdefault(item["kind"], []).append(item)
        self.assertEqual({k: v[0]["tier"] for k, v in by_kind.items() if k.startswith("docker")}, {
            "docker-dangling-images": "safe", "docker-build-cache": "safe", "docker-networks": "safe",
            "docker-container": "confirm", "docker-volume": "confirm", "docker-image": "confirm",
        })
        self.assertEqual([i["data"] for i in by_kind["docker-container"]], [{"id": "c0ffee"}])
        self.assertEqual([i["data"] for i in by_kind["docker-volume"]], [{"name": "orphan"}])
        self.assertEqual([i["data"] for i in by_kind["docker-image"]], [{"ref": "app:v1"}])

        (self.data / "docker.log").unlink()
        safe = [by_kind[k][0]["id"] for k in ("docker-dangling-images", "docker-build-cache", "docker-networks")]
        self.assertEqual(self.run_cleanup("apply", *safe).returncode, 0)
        self.assertEqual(sorted(self.docker_log()), ["builder prune -f", "image prune -f", "network prune -f"])

        (self.data / "docker.log").unlink()
        (self.data / "state").write_text("exited\n")
        confirm = [by_kind[k][0]["id"] for k in ("docker-container", "docker-volume", "docker-image")]
        self.assertEqual(self.run_cleanup("apply", "--confirmed", *confirm).returncode, 0)
        self.assertEqual(sorted(self.docker_log()), [
            "image rm app:v1", "inspect -f {{.State.Status}} c0ffee", "rm c0ffee", "volume rm orphan"])

    def test_container_started_after_scan_is_kept(self):
        (self.data / "docker-up").write_text("")
        (self.data / "df").write_text("")
        (self.data / "dfv").write_text(json.dumps({"Containers": [
            {"ID": "c0ffee", "Names": "old-db", "Image": "postgres:18", "State": "exited", "Status": "Exited", "Size": "1MB"}]}))
        item = self.items("docker-container")[0]
        (self.data / "state").write_text("running\n")
        (self.data / "docker.log").unlink()
        self.assertEqual(self.run_cleanup("apply", "--confirmed", item["id"]).returncode, 1)
        self.assertEqual(self.docker_log(), ["inspect -f {{.State.Status}} c0ffee"])

    def test_brew(self):
        self.add_stub("brew")
        items, _ = self.scan()
        cleanup = [i for i in items if i["kind"] == "brew-cleanup"]
        autoremove = [i for i in items if i["kind"] == "brew-autoremove"]
        self.assertEqual((cleanup[0]["tier"], autoremove[0]["tier"]), ("safe", "confirm"))
        self.assertIn("333.1MB", cleanup[0]["size_text"])
        self.assertIn("foo", "\n".join(autoremove[0]["detail"]))
        (self.data / "brew.log").unlink()
        self.assertEqual(self.run_cleanup("apply", cleanup[0]["id"]).returncode, 0)
        self.assertEqual((self.data / "brew.log").read_text().splitlines(), ["cleanup"])


if __name__ == "__main__":
    unittest.main(verbosity=1)
