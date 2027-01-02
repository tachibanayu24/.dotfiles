"""サイドバーの収集を、時刻と外部コマンドの応答を固定して確認する。"""

import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

feed = runpy.run_path("cmux/sidebar-feed.py")["main"].__globals__


def collect(**changes):
    """cmux に 1 回書き込んだ説明文を返す。"""
    notes = []

    def sh(*cmd, **kwargs):
        if cmd[0] == feed["CMUX"] and cmd[1] == "workspace-action":
            notes.append(json.loads(cmd[-1].removeprefix("@sys ")))
        return "1"

    defaults = dict(sh=sh, cmux_pid=lambda: 1, take_lock=lambda host: True, alive=lambda host: not notes,
                    carrier=lambda: (True, "anchor", []), counters=lambda: None, agent_states=lambda: None,
                    tty_workspaces=lambda: None, agent_ports=lambda: None)
    with patch.dict(feed, {**defaults, **changes}), patch("threading.Thread.start"), patch("time.sleep"):
        feed["main"]()
    return notes[0]


class SidebarFeedTest(unittest.TestCase):
    def test_machine_metrics(self):
        # 共通の収集項目は手元と接続先の両方に渡し、取得時刻は手元で記録する
        with patch.dict(feed, machine_metrics=lambda *args, **specific: {**specific, "extra": lambda: {"pct": 42}},
                        agent_states=lambda: None, docker_usage=lambda **kwargs: None,
                        sh=lambda *args, **kwargs: "1"), patch.dict(os.environ):
            local = collect()
            remote = feed["probe"]([])
        self.assertEqual(local["extra"], {"pct": 42})
        self.assertIn("extra", local["collectedAt"])
        self.assertEqual(remote["extra"], local["extra"])
        self.assertIn("bat", local)
        self.assertIn("swap", remote)

    def test_net_elapsed_time(self):
        # システム時計が 1 時間進んでも、通信量は計測した 5 秒間の平均にする
        for local in (True, False):
            samples = iter([("en0", 0, 0), ("en0", 5000000, 500)])
            with self.subTest(local=local), patch("time.time", return_value=1000) as clock, \
                    patch("time.monotonic", side_effect=[10, 15]), patch("time.sleep"):
                def counters():
                    clock.return_value += 3605
                    return next(samples)

                with patch.dict(feed, counters=counters):
                    if local:
                        note = collect(counters=counters)
                        self.assertEqual(note["collectedAt"]["net"], int(clock()))
                        net = note["net"]
                    else:
                        net = feed["net_rate"]()
                self.assertEqual(net, {"down": 8000000, "up": 800})

    def test_docker_mebibytes(self):
        self.assertEqual(feed["mebibytes"]("20GiB"), 20480)
        self.assertAlmostEqual(feed["mebibytes"]("20GB"), 19073.486328125)

    def test_disk_survives_timeout_until_retry_finishes(self):
        storage = feed["Feed"](feed["docker_disk"], feed["DOCKER_DISK_INTERVAL"], feed["DOCKER_DISK_MAX_AGE"])
        with patch("time.time", return_value=1000) as clock:
            def pause(seconds):
                clock.return_value += seconds
                raise StopIteration

            def timeout(cmd, **kwargs):
                clock.return_value += kwargs["timeout"]
                raise subprocess.TimeoutExpired(cmd, kwargs["timeout"])

            with patch("time.sleep", side_effect=pause):
                with patch("subprocess.run", return_value=subprocess.CompletedProcess([], 0, "1GiB\t1MiB")), \
                        self.assertRaises(StopIteration):
                    storage.run()
                with patch("subprocess.run", side_effect=timeout), self.assertRaises(StopIteration):
                    storage.run()
            # 再取得に 59 秒かかっても応答が返るまで前回の値を表示する
            clock.return_value += 59
            self.assertEqual(storage.latest(), [1024, 1])

    def test_disk_expires(self):
        slow = subprocess.TimeoutExpired("docker", 60)
        storage = feed["Feed"](feed["docker_disk"], feed["DOCKER_DISK_INTERVAL"], feed["DOCKER_DISK_MAX_AGE"])
        # 実際に待たずに、成功のあとタイムアウトが続く 3 回の収集を進める
        with patch("subprocess.run", side_effect=[subprocess.CompletedProcess([], 0, "1GiB\t1MiB"), slow, slow]), \
             patch("time.sleep", side_effect=StopIteration), patch("time.time") as clock:
            for now, expected in [(1000, [1024, 1]), (1300, [1024, 1]), (1900, None)]:
                clock.return_value = now
                with self.assertRaises(StopIteration):
                    storage.run()
                self.assertEqual(storage.latest(), expected)

    @patch("shutil.which", return_value="docker")
    def test_docker_count(self, which):
        listing = subprocess.CompletedProcess([], 0, "a\tapp-1\tapp\nb\tapp-2\tapp\n")
        for stats in [subprocess.CompletedProcess([], 0, "a\t1%\t1MiB\nb\t--\t2MiB"),
                      subprocess.CompletedProcess([], 0, "a\t1%\t1MiB\nc\t1%\t1MiB"),
                      subprocess.CompletedProcess([], 1, ""), subprocess.TimeoutExpired("docker", 1)]:
            with self.subTest(stats=stats), patch("subprocess.run", side_effect=[listing, stats, subprocess.CompletedProcess([], 0, "10485760")]):
                result = feed["docker_usage"]()
                self.assertEqual(result["n"], 2)
                self.assertIsNone(result.get("cpu"))
                if isinstance(stats, subprocess.CompletedProcess) and "--" in stats.stdout:
                    self.assertEqual(result["mem"], 3)
                else:
                    self.assertIsNone(result.get("mem"))

    @patch("shutil.which", return_value="docker")
    def test_docker_order(self, which):
        commands = []
        def run(cmd, **kwargs):
            commands.append(cmd[1])
            return subprocess.CompletedProcess(cmd, 0, {"ps": "a\tapp\t", "stats": "a\t1%\t1MiB"}.get(cmd[1], ""))

        with patch("subprocess.run", side_effect=run):
            self.assertEqual(feed["docker_usage"]()["n"], 1)
        self.assertEqual(commands[:2], ["ps", "stats"])

    def test_slow_ports(self):
        with patch("time.time", return_value=1000) as clock:
            def slow():
                clock.return_value += 31
                return [1234]

            note = collect(agent_ports=slow, cpu=lambda cores: {"pct": 31})
            self.assertLess(clock() - note["at"], 30)
            self.assertEqual(note["cpu"], {"pct": 31})

    def test_expired_before_write(self):
        # ほかの項目の収集中に期限を過ぎた数値を、新しい説明文で延命しない
        with patch("time.time", return_value=1000) as clock:
            def slow():
                clock.return_value += 31
                return {"pct": 6}

            note = collect(battery=lambda: {"pct": 87}, cpu=lambda cores: {"pct": 31}, disk=slow)
            self.assertIsNone(note.get("bat"))
            self.assertIsNone(note.get("cpu"))
            self.assertEqual(note["disk"], {"pct": 6})
            self.assertEqual(note["at"], 1031)

    def test_collection_times_survive_delayed_write(self):
        with patch("time.time", return_value=1000) as clock:
            def disk():
                clock.return_value += 10
                return {"pct": 6}

            def carrier():
                clock.return_value += 15
                return True, "anchor", []

            note = collect(cpu=lambda cores: {"pct": 31}, disk=disk, agent_states=lambda: [], carrier=carrier)
            self.assertEqual(note["at"], 1025)
            stamps = note.get("collectedAt", {})
            self.assertEqual([stamps.get(key) for key in ("cpu", "disk", "agents")], [1000, 1010, 1010])

    def test_owner_exit_during_collection(self):
        # 収集を待っている間に、別のスレッドが cmux の終了を検出できること
        exited = threading.Event()
        started = threading.Event()
        def alive(pid):
            if threading.current_thread() is threading.main_thread():
                return not started.is_set()
            started.wait(2)
            return False

        def slow(*args, **kwargs):
            started.set()
            self.assertTrue(exited.wait(1))
            return "1"

        with patch.dict(feed, sh=slow, cmux_pid=lambda: 1, take_lock=lambda host: True, alive=alive,
                        counters=lambda: None), patch.object(feed["Feed"], "run", return_value=None), \
                patch("os._exit", side_effect=lambda code: exited.set()), patch("time.sleep"):
            feed["main"]()

    def test_takeover_after_slow_collection(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(feed, LOCK=folder + "/lock", alive=lambda pid: pid == 222):
            old = feed["take_lock"](111)
            with old:
                def wait(seconds):
                    if pause.call_count == 16:
                        old.close()

                with patch("time.sleep", side_effect=wait) as pause:
                    current = feed["take_lock"](222)
                self.assertIsNotNone(current)
                with current:
                    self.assertIsNone(feed["take_lock"](222))

    def test_local_timeout_keeps_original_timestamp(self):
        with patch("time.time", return_value=1000) as clock:
            rows = [{"phase": "waiting"}]
            previous = feed["agent_reading"](None, rows)
            for case in json.loads(Path("scripts/fleet-cases.json").read_text())["local"]:
                clock.return_value = 1000 + case["age"]
                self.assertEqual(feed["agent_reading"](previous, None), (rows, 1000) if case["keep"] else None)
            self.assertEqual(feed["agent_reading"](previous, []), ([], 1030))

    def test_remote_outage(self):
        old = {"name": "box", "up": True, "agents": [{"phase": "busy"}]}
        failed = {"name": "box", "up": False}
        with patch.dict(feed, remote_status=lambda host: old), patch("time.time", return_value=1000):
            collect_remote = feed["Remote"]("box")
            collect_remote()
        with patch.dict(feed, remote_status=lambda host: failed), patch("time.time") as clock:
            for case in json.loads(Path("scripts/fleet-cases.json").read_text())["remote"]:
                clock.return_value = 1000 + case["age"]
                latest = collect_remote()
                self.assertEqual(latest["up"], case["keep"])
                if case["keep"]:
                    self.assertEqual(latest["at"], 1000)

    def test_remote_agents_only_use_unique_directories(self):
        row = {"phase": "busy", "cwd": "/a", "surfaceId": "remote", "workspaceId": "remote"}
        space = {"id": "W", "remote": {"destination": "box"}, "current_directory": "/a"}
        def mapped(rows, spaces):
            machine = {"name": "box", "up": True, "agents": rows, "git": {}}
            return feed["remote_payload"](machine, spaces)["agents"]
        one = mapped([row], [space])[0]
        self.assertEqual(one["workspaceId"], "w")
        self.assertIsNone(one.get("surfaceId"))
        self.assertNotIn("cwd", one)
        self.assertIsNone(mapped([row, row], [space])[0]["workspaceId"])
        self.assertIsNone(mapped([row], [space, dict(space, id="X")])[0]["workspaceId"])

    def test_pending_remote(self):
        with patch.dict(os.environ, REMOTE_DEV_HOST="box"):
            self.assertEqual(collect().get("remote", {}).get("name"), "box")

    def test_session_states(self):
        table = json.loads(Path("scripts/session-state-cases.json").read_text())
        board = {row["state"]: row["board"] for row in table["names"]}
        phases = json.loads(subprocess.check_output(
            ["node", "scripts/session-state.mjs"], input=json.dumps(table["cases"]), text=True))
        self.assertEqual(len(phases), len(table["cases"]))
        for case, phase in zip(table["cases"], phases):
            with self.subTest(case=case["name"]):
                agents = [{"workspaceId": "w", "surfaceId": "s", "phase": phase}]
                note = collect(agent_states=lambda: agents)
                self.assertEqual([row["phase"] for row in note["agents"]], [board[case["state"]]])

    def test_agent_counts(self):
        agents = [{"workspaceId": "w", "phase": phase} for phase in ("waiting", "busy", "ended", "working")]
        expected = [{"workspaceId": "w", "phase": phase} for phase in ("waiting", "busy", "busy")]
        with patch.dict(feed, agent_states=lambda: agents, sh=lambda *args, **kwargs: "",
                        net_rate=lambda: None, docker_usage=lambda **kwargs: None), patch.dict(os.environ):
            self.assertEqual(feed["probe"]([])["agents"], expected)
        self.assertEqual(collect(agent_states=lambda: agents)["agents"], expected)

    def test_remote_directory_changed(self):
        # SSH の応答を待っているあいだに同じワークスペースで別の場所へ移動した
        def sh(*cmd, **kwargs):
            if cmd[0] != feed["CMUX"]:
                return "1"
            if cmd[1] == "workspace-action":
                notes.append(json.loads(cmd[-1].removeprefix("@sys ")))
                return ""
            if cmd[1] == "workspace-group":
                return '{"groups":[{"anchor_workspace_ref":"anchor"}]}'
            return json.dumps({"workspaces": [
                {"ref": "anchor"}, {"ref": "w", "id": "A", "remote": {"destination": "box"},
                                    "current_directory": next(paths)}]})

        notes, paths = [], iter(["/first", "/second"])
        result = subprocess.CompletedProcess([], 0, '{"git":{"/first":["feat",true]}}')
        with patch.dict(feed, sh=sh), patch("subprocess.run", return_value=result):
            remote = feed["remote_status"]("box")
        original = feed["Feed"]

        def cached(collect, *args, **kwargs):
            source = original(collect, *args, **kwargs)
            if source.interval == feed["REMOTE_INTERVAL"]:
                source.value, source.updated_at = remote, time.time()
            return source

        with patch.dict(os.environ, REMOTE_DEV_HOST="box"), patch.dict(feed, Feed=cached, sh=sh,
                cmux_pid=lambda: 1, take_lock=lambda host: True, alive=lambda host: not notes, counters=lambda: None,
                agent_states=lambda: None, agent_ports=lambda: None, tty_workspaces=lambda: None), \
                patch("threading.Thread.start"), patch("time.sleep"):
            feed["main"]()
        self.assertEqual(notes[0]["remote"]["git"], {})

    def test_git_status_failed(self):
        for failure in (subprocess.TimeoutExpired("git", 5), subprocess.CompletedProcess([], 1, "")):
            with self.subTest(failure=failure), patch("subprocess.run", side_effect=[
                    subprocess.CompletedProcess([], 0, "main\n"), failure]):
                self.assertIsNone(feed["git_state"]("/repo"))

    def test_probe_slow_swap(self):
        ready = threading.Event()
        try:
            with patch.dict(feed, PROBE_SECONDS=0.3, sh=lambda *args, **kwargs: "1024", memory=lambda total: {"pct": 11},
                            swap=lambda total: ready.wait(2), net_rate=lambda: None, agent_states=lambda: None,
                            docker_usage=lambda **kwargs: None), patch.dict(os.environ):
                found = feed["probe"]([])
                self.assertEqual(found["mem"], {"pct": 11})
                self.assertIsNone(found["swap"])
        finally:
            ready.set()

    def test_probe_deadline(self):
        # メモリ容量だけが締め切りに間に合わなくても、CPU は取得できる
        ready = threading.Event()

        def sh(*cmd, **kwargs):
            if cmd[-1] == "hw.memsize":
                ready.wait(2)
                return ""
            return ""

        try:
            with patch.dict(feed, PROBE_SECONDS=0.3, sh=sh, memory=lambda total: None, swap=lambda total: None,
                            cpu=lambda cores: {"pct": 3}, net_rate=lambda: None,
                            agent_states=lambda: None, docker_usage=lambda **kwargs: None), patch.dict(os.environ):
                start = time.monotonic()
                found = feed["probe"]([])
                self.assertLess(time.monotonic() - start, 1.5)
                self.assertEqual(found["cpu"], {"pct": 3})
        finally:
            ready.set()


if __name__ == "__main__":
    unittest.main()
