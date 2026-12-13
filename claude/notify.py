#!/usr/bin/python3
"""Claude Code のフックから、スマホへ通知を送る。

Stop（手番の終わり）と Notification（許可や質問の待ち）で呼ばれる。送り先は ntfy のトピックで、
その URL を ~/.config/claude-notify/url に 1 行で書く。トピック名を知っていれば誰でも読めるので、
このファイルはリポジトリに入れない。ファイルが無いマシンでは何もしない。

通知をタップすると、Remote Control でつながっているセッションを Claude アプリで開く。
フックが失敗するとセッションの邪魔になるので、何が起きても黙って成功で終わる。
"""
import datetime
import json
import os
import subprocess
import sys
import time
import urllib.parse
import urllib.request

CONFIG = "~/.config/claude-notify/url"
# これより短い手番は、端末の前で見ているはずなので送らない
MIN_TURN_SECONDS = 60
MESSAGE_LIMIT = 300
WAITING = ("permission_prompt", "elicitation_dialog")
TAIL_BYTES = 4_000_000
# 通知に出す絵（Claude Code の起動画面のマスコットを、同じ形と色で描いたもの）。
# ntfy は URL でしか受け取らないので、公開されているこのリポジトリのものを指す
ICON = "https://raw.githubusercontent.com/tachibanayu24/.dotfiles/master/claude/notify-icon.png"


def is_prompt(entry):
    if entry.get("type") != "user" or entry.get("isMeta") or entry.get("isCompactSummary"):
        return False
    content = (entry.get("message") or {}).get("content")
    if isinstance(content, str):
        return True
    return isinstance(content, list) and not any(
        isinstance(block, dict) and block.get("type") == "tool_result" for block in content
    )


def turn_started_at(transcript_path):
    """最後に本人が入力した時刻。読めなければ None。"""
    try:
        with open(transcript_path, "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - TAIL_BYTES))
            lines = f.read().decode("utf-8", "replace").splitlines()
    except (OSError, TypeError):
        return None
    for line in reversed(lines):
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if not isinstance(entry, dict) or not is_prompt(entry):
            continue
        try:
            at = datetime.datetime.strptime(entry["timestamp"][:19], "%Y-%m-%dT%H:%M:%S")
        except (KeyError, TypeError, ValueError):
            return None
        return at.replace(tzinfo=datetime.timezone.utc).timestamp()
    return None


def workspace_title(env):
    """このセッションがいる cmux のワークスペースの名前。cmux の外や、聞けなかったときは None。"""
    workspace_id = env.get("CMUX_WORKSPACE_ID")
    if not workspace_id:
        return None
    try:
        done = subprocess.run(
            [env.get("CMUX_BUNDLED_CLI_PATH") or "cmux", "workspace", "list", "--json"],
            capture_output=True, text=True, timeout=3, env=dict(env, CMUX_QUIET="1"),
        )
        for workspace in json.loads(done.stdout)["workspaces"]:
            if workspace.get("id") == workspace_id:
                return workspace.get("title") or None
    except Exception:
        pass
    return None


def cut(text):
    text = " ".join(str(text or "").split())
    if len(text) > MESSAGE_LIMIT:
        text = text[: MESSAGE_LIMIT - 1] + "…"
    return text


def build(event, env, now, workspace=None):
    """送る内容。送らないときは None。"""
    kind = event.get("hook_event_name")
    if kind == "Stop":
        started = turn_started_at(event.get("transcript_path"))
        if started is not None and now - started < MIN_TURN_SECONDS:
            return None
        label, message = "DONE", event.get("last_assistant_message")
    elif kind == "Notification" and event.get("notification_type") in WAITING:
        label, message = "WAIT", event.get("message")
    else:
        return None

    name = workspace or os.path.basename(str(event.get("cwd") or "").rstrip("/")) or "Claude Code"
    payload = {"title": "[%s] %s" % (label, name), "message": cut(message) or label, "icon": ICON}
    bridge = env.get("CLAUDE_CODE_BRIDGE_SESSION_ID")
    if bridge:
        payload["click"] = "https://claude.ai/code/" + bridge
    return payload


def send(url, payload):
    parts = urllib.parse.urlsplit(url)
    body = dict(payload, topic=parts.path.strip("/"))
    request = urllib.request.Request(
        "%s://%s/" % (parts.scheme, parts.netloc),
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    urllib.request.urlopen(request, timeout=5).close()


def main():
    with open(os.path.expanduser(CONFIG)) as f:
        url = f.read().strip()
    if not url:
        return
    payload = build(json.load(sys.stdin), os.environ, time.time(), workspace_title(os.environ))
    if payload:
        send(url, payload)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
