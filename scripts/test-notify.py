"""claude/notify.py（フックからスマホへ送る通知）のテスト。"""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "claude", "notify.py")

spec = importlib.util.spec_from_file_location("notify", SCRIPT)
notify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(notify)

NOW = 1_800_000_000.0


def iso(seconds_ago):
    import datetime

    at = datetime.datetime.fromtimestamp(NOW - seconds_ago, datetime.timezone.utc)
    return at.strftime("%Y-%m-%dT%H:%M:%S.000Z")


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.transcript = os.path.join(self.tmp.name, "t.jsonl")

    def write_transcript(self, *entries):
        with open(self.transcript, "w") as f:
            for entry in entries:
                f.write(json.dumps(entry) + "\n")

    def prompt(self, seconds_ago, text="やって"):
        return {"type": "user", "timestamp": iso(seconds_ago), "message": {"content": text}}

    def tool_result(self, seconds_ago):
        return {
            "type": "user",
            "timestamp": iso(seconds_ago),
            "message": {"content": [{"type": "tool_result", "content": "ok"}]},
        }

    def stop(self, **extra):
        event = {
            "hook_event_name": "Stop",
            "session_id": "abc",
            "cwd": "/somewhere/factory",
            "transcript_path": self.transcript,
            "last_assistant_message": "3 本ともマージしました。",
        }
        event.update(extra)
        return event

    def build(self, event, env=None, workspace=None):
        return notify.build(event, env or {}, NOW, workspace)


class StopTest(Case):
    def test_a_long_turn_is_reported_with_what_was_said_last(self):
        self.write_transcript(self.prompt(600), self.tool_result(5))
        got = self.build(self.stop(), {"CLAUDE_CODE_BRIDGE_SESSION_ID": "session_01X"})
        self.assertEqual(got["title"], "[DONE] factory")
        self.assertEqual(got["message"], "3 本ともマージしました。")
        self.assertEqual(got["click"], "https://claude.ai/code/session_01X")

    def test_it_carries_an_icon(self):
        self.write_transcript(self.prompt(600))
        icon = self.build(self.stop())["icon"]
        self.assertTrue(icon.startswith("https://") and icon.endswith("/claude/notify-icon.png"))
        with open(os.path.join(ROOT, "claude", "notify-icon.png"), "rb") as f:
            self.assertEqual(f.read(8), b"\x89PNG\r\n\x1a\n")

    def test_a_short_turn_is_not_reported(self):
        self.write_transcript(self.prompt(20), self.tool_result(5))
        self.assertIsNone(self.build(self.stop()))

    def test_tool_results_do_not_restart_the_turn(self):
        self.write_transcript(self.prompt(600), self.tool_result(5))
        self.assertIsNotNone(self.build(self.stop()))

    def test_the_summary_after_compaction_does_not_start_a_turn(self):
        summary = self.prompt(10, "This session is being continued")
        summary["isCompactSummary"] = True
        self.write_transcript(self.prompt(600), summary)
        self.assertIsNotNone(self.build(self.stop()))

    def test_a_turn_whose_start_cannot_be_read_is_reported(self):
        self.assertIsNotNone(self.build(self.stop(transcript_path="/nonexistent")))

    def test_the_workspace_name_is_used_when_there_is_one(self):
        self.write_transcript(self.prompt(600))
        self.assertEqual(self.build(self.stop(), workspace="Factory kitting")["title"], "[DONE] Factory kitting")

    def test_without_remote_control_there_is_nothing_to_open(self):
        self.write_transcript(self.prompt(600))
        self.assertNotIn("click", self.build(self.stop()))

    def test_a_long_message_is_cut(self):
        self.write_transcript(self.prompt(600))
        got = self.build(self.stop(last_assistant_message="あ" * 1000))
        self.assertEqual(len(got["message"]), notify.MESSAGE_LIMIT)
        self.assertTrue(got["message"].endswith("…"))


class NotificationTest(Case):
    def event(self, kind, message="Claude needs your permission to use Bash"):
        return {
            "hook_event_name": "Notification",
            "session_id": "abc",
            "cwd": "/somewhere/factory",
            "notification_type": kind,
            "message": message,
        }

    def test_a_permission_prompt_is_reported(self):
        got = self.build(self.event("permission_prompt"))
        self.assertEqual(got["title"], "[WAIT] factory")
        self.assertEqual(got["message"], "Claude needs your permission to use Bash")

    def test_a_question_is_reported(self):
        self.assertIsNotNone(self.build(self.event("elicitation_dialog")))

    def test_idling_is_not_reported_because_the_end_of_the_turn_already_was(self):
        self.assertIsNone(self.build(self.event("idle_prompt")))


class OtherEventTest(Case):
    def test_other_events_are_ignored(self):
        self.assertIsNone(self.build({"hook_event_name": "PostToolUse"}))


class Receiver(BaseHTTPRequestHandler):
    received = []

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        Receiver.received.append((self.path, json.loads(body)))
        self.send_response(200)
        self.end_headers()

    def log_message(self, *args):
        pass


class EndToEndTest(Case):
    def run_hook(self, event, home):
        env = {"HOME": home, "PATH": "/usr/bin:/bin", "CLAUDE_CODE_BRIDGE_SESSION_ID": "session_01X"}
        return subprocess.run(
            [sys.executable, SCRIPT], input=json.dumps(event), env=env,
            capture_output=True, text=True, timeout=20,
        )

    def test_it_posts_to_the_topic_written_in_the_config(self):
        server = HTTPServer(("127.0.0.1", 0), Receiver)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        home = self.tmp.name
        os.makedirs(os.path.join(home, ".config", "claude-notify"))
        with open(os.path.join(home, ".config", "claude-notify", "url"), "w") as f:
            f.write("http://127.0.0.1:%d/my-topic\n" % server.server_port)
        Receiver.received.clear()

        done = self.run_hook(self.stop(transcript_path="/nonexistent"), home)

        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout, "")
        (path, body), = Receiver.received
        self.assertEqual(path, "/")
        self.assertEqual(body["topic"], "my-topic")
        self.assertEqual(body["title"], "[DONE] factory")
        self.assertEqual(body["click"], "https://claude.ai/code/session_01X")

    def test_the_title_carries_the_name_of_the_cmux_workspace(self):
        stub = os.path.join(self.tmp.name, "cmux")
        with open(stub, "w") as f:
            f.write("#!/bin/sh\n[ \"$1 $2 $3\" = 'workspace list --json' ] || exit 1\n")
            f.write("echo '{\"workspaces\":[{\"id\":\"A\",\"title\":\"Private\"},{\"id\":\"B\",\"title\":\"Factory kitting\"}]}'\n")
        os.chmod(stub, 0o755)
        self.assertEqual(notify.workspace_title({"CMUX_WORKSPACE_ID": "B", "CMUX_BUNDLED_CLI_PATH": stub}), "Factory kitting")
        self.assertIsNone(notify.workspace_title({"CMUX_WORKSPACE_ID": "Z", "CMUX_BUNDLED_CLI_PATH": stub}))
        self.assertIsNone(notify.workspace_title({"CMUX_WORKSPACE_ID": "B", "CMUX_BUNDLED_CLI_PATH": "/nonexistent"}))
        self.assertIsNone(notify.workspace_title({"CMUX_BUNDLED_CLI_PATH": stub}))

    def test_without_the_config_it_does_nothing_and_succeeds(self):
        done = self.run_hook(self.stop(transcript_path="/nonexistent"), self.tmp.name)
        self.assertEqual((done.returncode, done.stdout), (0, ""))

    def test_an_unreachable_server_does_not_fail_the_hook(self):
        home = self.tmp.name
        os.makedirs(os.path.join(home, ".config", "claude-notify"))
        with open(os.path.join(home, ".config", "claude-notify", "url"), "w") as f:
            f.write("http://127.0.0.1:1/my-topic\n")
        done = self.run_hook(self.stop(transcript_path="/nonexistent"), home)
        self.assertEqual((done.returncode, done.stdout), (0, ""))

    def test_broken_input_does_not_fail_the_hook(self):
        done = subprocess.run(
            [sys.executable, SCRIPT], input="not json", env={"HOME": self.tmp.name},
            capture_output=True, text=True, timeout=20,
        )
        self.assertEqual((done.returncode, done.stdout), (0, ""))


if __name__ == "__main__":
    unittest.main()
