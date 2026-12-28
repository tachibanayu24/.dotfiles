#!/bin/bash
# 手元の環境を変えずに dotfiles を検査する。一時ディレクトリを HOME にして install.sh を流す。
#   ./scripts/test.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 本物の brew、code、git を呼ばないよう、PATH を最小にする。必要な偽物は STUB に置く
SAFE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
STUB="$TMP/stub"
mkdir -p "$STUB"

die() { echo "FAIL: $*" >&2; exit 1; }

# macOS 標準の bash 3.2 で流す
install() { # HOME [引数...]
    local home="$1"; shift
    HOME="$home" PATH="$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew "$@" 2> "$TMP/stderr.log" || { cat "$TMP/stderr.log" >&2; return 1; }
    [ ! -s "$TMP/stderr.log" ] || { cat "$TMP/stderr.log" >&2; die "install.sh が標準エラーに出力した"; }
}

# HOME の中身（種類、リンク先、ファイルの中身）を 1 行ずつ書き出す。前後で比べるために使う
snapshot() {
    (cd "$1" && find . -print | LC_ALL=C sort | while IFS= read -r p; do
        if [ -L "$p" ]; then
            echo "L $p -> $(readlink "$p")"
        elif [ -d "$p" ]; then
            echo "D $p"
        else
            echo "F $p $(cksum < "$p")"
        fi
    done)
}

assert_link() { # リンク 期待するリンク先
    [ -L "$1" ] || die "リンクではない: $1"
    [ "$(readlink "$1")" = "$2" ] || die "リンク先が違う: $1 -> $(readlink "$1")（期待 $2）"
    [ -e "$1" ] || die "リンク先が存在しない: $1"
}

echo "== 構文 =="
/bin/bash -n install.sh
/bin/bash -n scripts/test.sh
/bin/bash -n macos/defaults.sh
for f in .zshrc scripts/*.zsh; do
    zsh -n "$f"
done

echo "== エージェントの設定 =="
plutil -convert json -o /dev/null claude/settings.json || die "claude/settings.json が JSON として読めない"
plutil -convert json -o /dev/null codex/hooks.json || die "codex/hooks.json が JSON として読めない"
plutil -convert json -o /dev/null cmux/dock.json || die "cmux/dock.json が JSON として読めない"
/usr/bin/python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' cmux/sidebar-feed.py || die "cmux/sidebar-feed.py が Python として読めない"
# 公開されるので、このマシンだけのパスを入れない
if grep -n "/Users/" claude/settings.json codex/hooks.json agents/AGENTS.md; then die "決め打ちのパスが入っている"; fi

echo "== rm を書き直させるフック =="
if command -v node >/dev/null 2>&1; then
    node scripts/test-rm-rewrite.mjs
fi

echo "== Chrome のプロファイルを確認させるフック =="
if command -v node >/dev/null 2>&1; then
    node scripts/test-chrome-profile.mjs
fi
python3 -c 'import json,sys; m=[g.get("matcher") for g in json.load(open("claude/settings.json"))["hooks"]["PreToolUse"]]; sys.exit("mcp__claude-in-chrome__.*" not in m)' || die "Chrome のプロファイルを確認させるフックが settings.json に登録されていない"

echo "== 掃除のスキル =="
/usr/bin/python3 scripts/test-local-cleanup.py 2> "$TMP/cleanup.log" || { cat "$TMP/cleanup.log" >&2; die "掃除のスキルのテストが落ちた"; }
# 公開されるので、このマシンだけのパスを入れない
if grep -rn "/Users/" agents/skills; then die "決め打ちのパスが入っている"; fi

echo "== ドックの端末 =="
/bin/sh -n cmux/dock-control
# 偽の cmux に渡された引数を記録させ、再開コマンドの登録と、開くコマンドの選び方を確かめる
DOCK="$TMP/dock"
mkdir -p "$DOCK/bin" "$DOCK/home/.local/bin"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/cmux.log"\n' "$DOCK" > "$DOCK/bin/cmux"
printf '#!/bin/sh\necho board\n' > "$DOCK/home/.local/bin/agent-x"
printf '#!/bin/sh\necho fallback "$@"\n' > "$DOCK/bin/other"
chmod +x "$DOCK/bin/cmux" "$DOCK/home/.local/bin/agent-x" "$DOCK/bin/other"
dock() { HOME="$DOCK/home" PATH="$DOCK/bin:$SAFE_PATH" SHELL=/usr/bin/true "$ROOT/cmux/dock-control" "$@"; }
[ "$(dock agent-x other arg)" = "board" ] || die "dock-control が、入っているコマンドを開かない"
[ "$(tail -1 "$DOCK/cmux.log")" = "'$ROOT/cmux/dock-control' agent-x other arg" ] || die "dock-control が、自分を再開コマンドとして登録しない: $(cat "$DOCK/cmux.log")"
[ "$(dock agent-none other arg)" = "fallback arg" ] || die "dock-control が、代わりのコマンドを開かない"
dock agent-none || die "dock-control が、代わりが無いときにシェルを開かない"
# cmux が無いマシンでも開ける
[ "$(HOME="$DOCK/home" PATH="$SAFE_PATH" "$ROOT/cmux/dock-control" agent-x)" = "board" ] || die "dock-control が、cmux の無いマシンで開けない"

echo "== サイドバーの GitHub 集計 =="
cat > "$STUB/gh" <<'GH'
#!/bin/sh
[ "$*" = "api user -q .login" ] && { echo octo; exit 0; }
for flag in --state=open --archived=false "--limit 200" "--json url"; do
    case " $* " in *" $flag "*) ;; *) exit 1 ;; esac
done
case "$* " in
    "search prs"*' --review-requested=@me '*) echo '[]' ;;
    "search prs"*' --author=@me '*)
        case " $* " in
            *' --checks=failure '*) echo '[{"url":"p1"}]' ;;
            *) echo '[{"url":"p1"},{"url":"p2"}]' ;;
        esac ;;
    "search issues"*' --assignee=@me '*)
        case " $* " in *" --updated >=$CUTOFF "*) ;; *) exit 1 ;; esac
        echo '[{"url":"i1"},{"url":"i2"}]' ;;
    "search issues"*' --author=@me '*)
        case " $* " in *" --updated >=$CUTOFF "*) ;; *) exit 1 ;; esac
        echo '[{"url":"i3"},{"url":"i4"}]' ;;
    "search issues"*' --owner=octo '*)
        case " $* " in *" --updated >=$CUTOFF "*) ;; *) exit 1 ;; esac
        [ -z "$GH_FAIL" ] || exit 1
        echo '[{"url":"i2"},{"url":"i3"}]' ;;
    *) exit 1 ;;
esac
GH
chmod +x "$STUB/gh"
HOME="$TMP" PATH="$STUB:$SAFE_PATH" GH_FAIL= /usr/bin/python3 - <<'PY'
import os
import runpy
from datetime import datetime, timedelta, timezone

os.environ["CUTOFF"] = (datetime.now(timezone.utc).date() - timedelta(days=365)).isoformat()
feed = runpy.run_path("cmux/sidebar-feed.py")
assert "github_counts" in feed, "GitHub 集計が無い"
counts = feed["github_counts"]
assert counts() == {"rev": 0, "pr": 2, "failed": 1, "iss": 4}, "Issue の和集合か PR の内訳が違う"
os.environ["GH_FAIL"] = "1"
assert counts() is None, "検索の一部が失敗したのに値を返した"
PY

echo "== サイドバーのワークスペースごとの負荷 =="
/usr/bin/python3 - <<'PY'
import runpy

load = runpy.run_path("cmux/sidebar-feed.py")["workspace_load"]
table = """
  1  0 ??      1.0   100
 10  1 ttys001 2.0  1024
 11 10 ??     50.0  2048
 12 11 ??      3.5  1024
 13  1 ??      9.0  9999
 14 14 ??      1.0     1
 20  1 ttys002 0.4   512
壊れた行
"""
# 端末のプロセスと、端末から切り離された子孫を足す。親が launchd のものと、表に無い端末は入れない
assert load({"ttys001": "a", "ttys009": "b"}, table) == {"a": [56, 4]}, "子孫の合計が違う"
assert load({}, table) == {}, "端末が分からないのに値を返した"
PY

echo "== サイドバーに出さない、エージェント自身のポート =="
/usr/bin/python3 - <<'PY'
import runpy

ports = runpy.run_path("cmux/sidebar-feed.py")["agent_ports"]
listing = "p10\nf19\nn127.0.0.1:51782\np20\nf5\nn*:3210\nf6\nn[::1]:3210\np30\nf7\nn127.0.0.1:63680\nf8\nn127.0.0.1:63680\n"
commands = {10: "/home/someone/.local/bin/claude", 20: "node", 30: "claude"}
# 持ち主がエージェントのポートだけを、重複なく返す
assert ports(listing, commands.get) == [51782, 63680], ports(listing, commands.get)
assert ports("p20\nn*:3210\n", commands.get) == [], "エージェントのいないときに空を返さない"
PY

echo "== サイドバーの Docker の使用状況 =="
cat > "$STUB/docker" <<'DOCKER'
#!/bin/sh
[ "$DOCKER_MODE" = down ] && exit 1
case "$1" in
    ps)
        [ "$DOCKER_MODE" = empty ] && exit 0
        printf 'aaa\tapp-db-1\tapp\nbbb\tapp-web-1\tapp\nccc\tlonely\t\n' ;;
    system)
        [ "$DOCKER_MODE" = nodisk ] && exit 1
        printf '25.4GB\t18.42GB (72%%)\n31.38MB\t49.15kB (0%%)\n4.412GB\t1.43GB (32%%)\n7.577GB\t5.173GB\n' ;;
    stats)
        printf 'aaa\t1.50%%\t512MiB / 8GiB\nbbb\t0.25%%\t1.5GiB / 8GiB\nccc\t10.00%%\t100MiB / 8GiB\nzzz\t50.00%%\t9GiB / 8GiB\n' ;;
    *) exit 1 ;;
esac
DOCKER
chmod +x "$STUB/docker"
HOME="$TMP" PATH="$STUB:$SAFE_PATH" /usr/bin/python3 - <<'PY'
import os
import runpy

feed = runpy.run_path("cmux/sidebar-feed.py")
usage = feed["docker_usage"]
# ディスクは、イメージ、コンテナ、ボリューム、ビルドキャッシュの合計と、そのうち消せる量
disk = [35687, 23864]
# プロジェクトごとにまとめ、メモリの多い順に並べる。compose でないコンテナは名前で出す。一覧に無いコンテナは数えない
assert usage() == {"n": 3, "cpu": 12, "mem": 2148, "cap": 8192,
                   "top": [["app", 2, 2048], ["lonely", 1, 100]], "more": 0, "disk": disk}, usage()
os.environ["DOCKER_MODE"] = "empty"
assert usage() == {"n": 0, "disk": disk}, "コンテナが無いときの値が違う"
# ディスクだけ取れなくても、ほかの値は返す
feed["_DOCKER_DISK"].update(at=0.0, value=None)
os.environ["DOCKER_MODE"] = "nodisk"
assert usage()["disk"] is None and usage()["n"] == 3, "ディスクが取れないときの値が違う"
os.environ["DOCKER_MODE"] = "down"
assert usage() is None, "Docker が止まっているのに値を返した"
PY
rm "$STUB/docker"

echo "== サイドバーのエージェント状態 =="
cat > "$STUB/agent-board" <<'BOARD'
#!/bin/sh
[ "$*" = "--states" ] || exit 1
case "$RESULT" in
    ok) echo '[{"phase":"busy","workspaceId":"w","surfaceId":"s","sinceEpoch":10,"lastActivityAt":12}]' ;;
    empty) echo '[]' ;;
    broken) echo '[null]' ;;
    timeout) exec /usr/bin/python3 -c 'import time; time.sleep(3); print("[]")' ;;
    *) exit 1 ;;
esac
BOARD
chmod +x "$STUB/agent-board"
HOME="$TMP" PATH="$STUB:$SAFE_PATH" /usr/bin/python3 - <<'PY'
import json
import os
import runpy
from pathlib import Path
from unittest.mock import patch

main = runpy.run_path("cmux/sidebar-feed.py")["main"]
feed = main.__globals__
notes = []
original_sh = feed["sh"]

def sh(*cmd, **kwargs):
    if cmd[0] == feed["CMUX"]:
        assert "--description" in cmd
        notes.append(json.loads(cmd[-1].removeprefix("@sys ")))
        return "ok"
    if cmd[0] == "sysctl":
        return "1"
    if cmd[0] == "scutil":
        return "my-mac\n"
    return original_sh(*cmd, **kwargs)

def collect(result):
    os.environ["RESULT"] = result
    with patch.dict(feed, sh=sh, cmux_pid=lambda: 1, take_lock=lambda host: True,
                    carrier=lambda: (True, "anchor"), alive=lambda host: not notes, counters=lambda: None,
                    battery=lambda: None, cpu=lambda cores: None, memory=lambda total: None,
                    tty_workspaces=lambda: {"ttys001": "w"}, workspace_load=lambda owners: {"w": [3, 20]},
                    agent_ports=lambda: [51782]), \
         patch("threading.Thread.start"), patch("time.sleep"):
        main()
    return notes.pop()

assert collect("ok").get("agents") == [
    {"phase":"busy", "workspaceId":"w", "surfaceId":"s", "sinceEpoch":10, "lastActivityAt":12}
], "agent-board の結果が説明文に載らない"
assert collect("ok").get("load") == {"w": [3, 20]}, "ワークスペースごとの負荷が説明文に載らない"
assert collect("ok").get("name") == "my-mac", "このマシンの名前が説明文に載らない"
assert collect("ok").get("agentPorts") == [51782], "エージェント自身のポートが説明文に載らない"
stub = Path(os.environ["PATH"].split(":")[0]) / "agent-board"
local = Path.home() / ".local/bin/agent-board"
local.parent.mkdir(parents=True)
stub.rename(local)
assert collect("empty").get("agents") == [], "空の一覧を載せない"
for result in ("fail", "broken", "timeout"):
    assert "agents" not in collect(result), result
local.unlink()
assert "agents" not in collect("absent"), "未導入でも一覧を載せている"
PY

echo "== 動いているセッションの書き留め =="
cat > "$STUB/sysctl" <<'SYSCTL'
#!/bin/sh
[ "$2" = kern.boottime ] && [ -n "$BOOT_FILE" ] || exec /usr/sbin/sysctl "$@"
echo "{ sec = $(cat "$BOOT_FILE"), usec = 1 } Mon Dec 28 00:00:00 2026"
SYSCTL
chmod +x "$STUB/sysctl"
mkdir -p "$TMP/ashome/.claude/sessions"
echo 100 > "$TMP/boot"
HOME="$TMP/ashome" PATH="$STUB:$SAFE_PATH" BOOT_FILE="$TMP/boot" /usr/bin/python3 - <<'PY'
import json
import os
import subprocess
from pathlib import Path

home = Path(os.environ["HOME"])
live = home / ".claude/sessions"
boot = Path(os.environ["BOOT_FILE"])
tool = os.path.abspath("remote/agent-sessions")
me = os.getpid()

def session(pid, sid, cwd, kind="interactive", name=""):
    (live / f"{pid}.json").write_text(json.dumps({"pid": pid, "sessionId": sid, "cwd": cwd, "kind": kind, "name": name}))

def record(event=None):
    done = subprocess.run([tool, "--record"], input=json.dumps(event or {}), text=True, capture_output=True)
    assert done.returncode == 0, done.stderr

def lost():
    done = subprocess.run([tool, "--lost"], text=True, capture_output=True)
    assert done.returncode == 0, done.stderr
    return [line.split("\t") for line in done.stdout.splitlines()]

session(me, "aaaa-1", "/work/app", name="直す\t件")
session(me + 0, "aaaa-1", "/work/app", name="直す\t件")
(live / "2.json").write_text(json.dumps({"pid": me, "sessionId": "bbbb-2", "cwd": "/work/lib", "kind": "interactive"}))
(live / "3.json").write_text(json.dumps({"pid": me, "sessionId": "cccc-3", "cwd": "/work/bg", "kind": "print"}))
(live / "4.json").write_text(json.dumps({"pid": 999999999, "sessionId": "dddd-4", "cwd": "/work/dead", "kind": "interactive"}))
(live / "5.json").write_text("not json")
(live / "6.json").write_text(json.dumps({"pid": me, "sessionId": "ffff-6", "cwd": "/work", "kind": "interactive", "entrypoint": "sdk-cli"}))
record()
saved = json.loads((home / ".local/state/agent-sessions/100.json").read_text())
assert sorted(one["id"] for one in saved) == ["aaaa-1", "bbbb-2"], f"動いている対話のセッションだけを書き留める: {saved}"
assert lost() == [], "再起動していないのに、失われたセッションがある"

# 終わろうとしているセッションは、書き留めから外す
# マシンが止まるときにも SessionEnd は来る（本人が終えたのではない）。そのセッションは、開き直す対象に残す
record({"hook_event_name": "SessionEnd", "session_id": "bbbb-2", "reason": "other"})
saved = json.loads((home / ".local/state/agent-sessions/100.json").read_text())
assert sorted(one["id"] for one in saved) == ["aaaa-1", "bbbb-2"], f"止められたセッションを書き留めから外した: {saved}"
# マシンが止まるときは、セッションが順に終わる。先に終わったものを、あとから終わるものの書き留めで消さない
session(999999998, "aaaa-1", "/work/app", name="直す\t件")
(live / f"{me}.json").unlink()
record({"hook_event_name": "SessionEnd", "session_id": "bbbb-2", "reason": "other"})
saved = json.loads((home / ".local/state/agent-sessions/100.json").read_text())
assert sorted(one["id"] for one in saved) == ["aaaa-1", "bbbb-2"], f"先に止められたセッションが書き留めから漏れた: {saved}"
(live / "999999998.json").unlink()
session(me, "aaaa-1", "/work/app", name="直す\t件")
record({"hook_event_name": "SessionEnd", "session_id": "bbbb-2", "reason": "prompt_input_exit"})
saved = json.loads((home / ".local/state/agent-sessions/100.json").read_text())
assert [one["id"] for one in saved] == ["aaaa-1"], saved
record({"hook_event_name": "Stop", "session_id": "bbbb-2"})

# 再起動した。プロセスは消え、Claude Code の書いたファイルも当てにしない
for path in live.glob("*.json"):
    path.unlink()
boot.write_text("200")
assert sorted(lost()) == [["/work/app", "aaaa-1", "直す 件"], ["/work/lib", "bbbb-2", ""]], f"前の起動で動いていたセッションを挙げる: {lost()}"
# 再起動のあとの最初のフックで、前の書き留めを失わない
(live / "9.json").write_text(json.dumps({"pid": me, "sessionId": "eeee-9", "cwd": "/work/new", "kind": "interactive"}))
record()
assert sorted(one[1] for one in lost()) == ["aaaa-1", "bbbb-2"], "再起動のあとのフックで、前の書き留めが消えた"
# 開き直したものは、もう挙げない
(live / "10.json").write_text(json.dumps({"pid": me, "sessionId": "aaaa-1", "cwd": "/work/app", "kind": "interactive"}))
assert [one[1] for one in lost()] == ["bbbb-2"], "開き直したセッションを、もう一度挙げた"
# 古い起動の書き留めは、数を限って残す
for old in range(1, 9):
    (home / f".local/state/agent-sessions/{old}.json").write_text("[]")
record()
kept = sorted(int(p.stem) for p in (home / ".local/state/agent-sessions").glob("*.json"))
assert kept == [6, 7, 8, 100, 200], kept
print("ok")
PY

echo "== つながれた側に残った端末の掃除 =="
/usr/bin/python3 - <<'PY'
import importlib.machinery, importlib.util
loader = importlib.machinery.SourceFileLoader("tidy", "remote/tidy")
tidy = importlib.util.module_from_spec(importlib.util.spec_from_loader("tidy", loader))
loader.exec_module(tidy)

assert tidy.seconds("05") == 5 and tidy.seconds("02:05") == 125 and tidy.seconds("1-01:00:00") == 90000, "ps の経過時間を読み違えた"

OLD = 3600
terminals = [
    {"id": "t-exited", "lifecycle": "exited", "title": "done"},
    {"id": "t-shown", "lifecycle": "running"},      # 画面に出ている、待っているだけのシェル
    {"id": "t-agent", "lifecycle": "running", "title": "busy"},  # 画面に出ていないが、エージェントが動いている
    {"id": "t-orphan", "lifecycle": "running"},     # 画面に出ていなくて、シェルが待っているだけ
    {"id": "t-young", "lifecycle": "running"},      # 開いたばかり
    {"id": "t-unknown", "lifecycle": "running"},    # プロセスが分からない
]
pids = {"t-shown": 10, "t-agent": 20, "t-orphan": 30, "t-young": 40, "t-unknown": -1}
table = {
    10: (1, OLD, "zsh"),
    20: (1, OLD, "sh"), 21: (20, OLD, "zsh"), 22: (21, OLD, "2.1.358"),
    30: (1, OLD, "sh"), 31: (30, OLD, "zsh"),
    40: (1, 5, "zsh"),
}
clients = [{"attached_terminal_ids": []}, {"attached_terminal_ids": ["t-shown"]}]
tabs = [{"id": "tab-%s" % t["id"], "content_kind": "terminal", "content_id": t["id"]} for t in terminals]
tabs.append({"id": "tab-web", "content_kind": "browser", "content_id": "b1"})
screens = [
    {"workspace_id": "w-live", "layout": {"root": {"kind": "split", "children": [
        {"kind": "leaf", "tab_ids": ["tab-t-shown"]}, {"kind": "leaf", "tab_ids": ["tab-t-exited"]}]}}},
    {"workspace_id": "w-agent", "layout": {"root": {"kind": "leaf", "tab_ids": ["tab-t-agent"]}}},
    {"workspace_id": "w-orphan", "layout": {"root": {"kind": "leaf", "tab_ids": ["tab-t-orphan"]}}},
    {"workspace_id": "w-web", "layout": {"root": {"kind": "leaf", "tab_ids": ["tab-web"]}}},
    {"workspace_id": "w-young", "layout": {"root": {"kind": "leaf", "tab_ids": ["tab-t-young", "tab-t-unknown"]}}},
]
workspaces = [{"id": w, "name": w} for w in ("w-live", "w-agent", "w-orphan", "w-web", "w-young", "w-empty")]
got = tidy.plan(terminals, clients, tabs, screens, workspaces, pids.get, table)
closed = sorted(ident for _, ident, _, _ in got)
assert closed == ["t-exited", "t-orphan", "w-empty", "w-orphan"], closed
PY
# 実物の流れ: cmux と ps を偽物にして、閉じる命令が選んだものにだけ出る
tidy_home="$TMP/tidy"
mkdir -p "$tidy_home/.local/bin" "$TMP/tidy-bin"
cat > "$tidy_home/.local/bin/cmux-tui" <<'CMUX'
#!/bin/sh
shift 2
if [ "$1" = --json ]; then
    case "$2 $3 $4" in
        "terminal list "*) echo '[{"id":"t1","lifecycle":"exited"},{"id":"t2","lifecycle":"running","title":"work"},{"id":"t3","lifecycle":"running"}]' ;;
        "client list "*) echo '[{"attached_terminal_ids":[]}]' ;;
        "tab list "*) echo '[{"id":"a","content_kind":"terminal","content_id":"t2"},{"id":"b","content_kind":"terminal","content_id":"t3"}]' ;;
        "screen list "*) echo '[{"workspace_id":"w1","layout":{"root":{"tab_ids":["a"]}}},{"workspace_id":"w2","layout":{"root":{"tab_ids":["b"]}}}]' ;;
        "workspace list "*) echo '[{"id":"w1","name":"one"},{"id":"w2","name":"two"}]' ;;
        "terminal t2 process") echo '{"pid":20}' ;;
        "terminal t3 process") echo '{"pid":30}' ;;
        *) exit 1 ;;
    esac
else
    echo "$*" >> "$HOME/closed"
fi
CMUX
printf '#!/bin/sh\nprintf "%%s\\n" "20 1 01:00:00 -zsh" "21 20 01:00:00 /x/claude" "30 1 01:00:00 -zsh"\n' > "$TMP/tidy-bin/ps"
chmod +x "$tidy_home/.local/bin/cmux-tui" "$TMP/tidy-bin/ps"
HOME="$tidy_home" PATH="$TMP/tidy-bin:$SAFE_PATH" remote/tidy -n > "$TMP/tidy.out"
[ ! -e "$tidy_home/closed" ] || die "-n なのに閉じた"
[ "$(cut -f4 "$TMP/tidy.out" | tr '\n' ' ')" = "t1 t3 w2 " ] || die "閉じる対象が違う: $(cat "$TMP/tidy.out")"
HOME="$tidy_home" PATH="$TMP/tidy-bin:$SAFE_PATH" remote/tidy > /dev/null
[ "$(tr '\n' ',' < "$tidy_home/closed")" = "terminal t1 close,terminal t3 close,workspace w2 close," ] || die "閉じた対象が違う: $(cat "$tidy_home/closed")"
echo "ok"

echo "== ファイルを本人の画面で開く =="
cat > "$STUB/cmux" <<'CMUX'
#!/bin/sh
if [ "$1 $2" = "workspace list" ]; then
    echo '{"workspaces":[{"ref":"workspace:1","current_directory":"/far/app"},{"ref":"workspace:2","current_directory":"/far/app","remote":{"destination":"box"}},{"ref":"workspace:3","current_directory":"/far/app/pkg","remote":{"destination":"box"}},{"ref":"workspace:4","current_directory":"/far/app","remote":{"destination":"other"}}]}'
    exit 0
fi
if [ "$1" = "tree" ]; then
    cat "$SHOW_TREE" 2>/dev/null || echo '{}'
    exit 0
fi
printf '%s\n' "$@" >> "$SHOW_LOG"
# 移動の 1 回目は、やり直しを求めて失敗する（cmux 0.65.2 の動き）
if [ "$3" = "navigate" ] && [ ! -e "$SHOW_LOG.retried" ]; then
    : > "$SHOW_LOG.retried"
    exit 1
fi
CMUX
cat > "$STUB/ssh" <<'SSH'
#!/bin/sh
printf '%s\n' "$@" > "$SHOW_LOG.ssh"
cat "$SHOW_FEED"
SSH
cat > "$STUB/open" <<'OPEN'
#!/bin/sh
printf '%s\n' "$@" > "$SHOW_LOG"
OPEN
chmod +x "$STUB/cmux" "$STUB/ssh" "$STUB/open"
mkdir -p "$TMP/show dir"
printf 'abcdef' > "$TMP/show dir/my file.txt"
HOME="$TMP/showhome" PATH="$STUB:$SAFE_PATH" SHOW_TREE="$TMP/show.tree" SHOW_LOG="$TMP/show.log" SHOW_FEED="$TMP/show.feed" SHOW_DIR="$TMP/show dir" /usr/bin/python3 - <<'PY'
import json
import os
import runpy
import subprocess
import threading
import urllib.error
import urllib.request
from pathlib import Path

show = runpy.run_path("remote/show")
folder = os.environ["SHOW_DIR"]
log = Path(os.environ["SHOW_LOG"])

server, port = show["serve"](folder, "secret")
threading.Thread(target=server.serve_forever, daemon=True).start()

def get(url, span=None):
    request = urllib.request.Request(url, headers={"Range": span} if span else {})
    try:
        with urllib.request.urlopen(request, timeout=5) as r:
            return r.status, r.read(), r.headers.get("Content-Range")
    except urllib.error.HTTPError as e:
        return e.code, b"", None

url = show["url_for"](port, "secret", "my file.txt")
assert url.endswith("/secret/my%20file.txt"), url
assert get(url)[:2] == (200, b"abcdef"), "ファイルを返さない"
assert get(url, "bytes=1-3") == (206, b"bcd", "bytes 1-3/6"), f"部分取得に応えない: {get(url, 'bytes=1-3')}"
assert get(url, "bytes=4-") == (206, b"ef", "bytes 4-5/6")
assert get(url, "bytes=-2") == (206, b"ef", "bytes 4-5/6")
assert get(url, "bytes=9-")[0] == 416
assert get(url.replace("secret", "guess"))[0] == 404, "合言葉が違っても返した"
assert get(f"http://localhost:{port}/my%20file.txt")[0] == 404, "合言葉が無くても返した"
assert get(show["url_for"](port, "secret"))[0] == 200, "ディレクトリの一覧を返さない"
server.shutdown()

# だれも読まなければ終わる
server, port = show["serve"](folder, "secret", idle=0.2)
threading.Thread(target=server.serve_forever, daemon=True).start()
import time
time.sleep(1.5)
try:
    urllib.request.urlopen(show["url_for"](port, "secret"), timeout=1)
    raise SystemExit("読まれていないサーバーが残っている")
except OSError:
    pass

# 手元では open に渡す
env = {k: v for k, v in os.environ.items() if k != "SSH_CONNECTION"}
target = os.path.join(folder, "my file.txt")
assert subprocess.run(["remote/show", target], env=env).returncode == 0
assert log.read_text().strip() == target, "手元で open に渡さない"
assert subprocess.run(["remote/show", "/nonexistent/x"], env=env, capture_output=True).returncode == 1

# 別のマシンでは、ファイルを HTTP で出し、開いてほしい URL を書く
log.unlink()
far = dict(env, SSH_CONNECTION="1 2 3 4")
done = subprocess.run([os.path.abspath("remote/show"), target], env=far, capture_output=True, text=True, cwd=folder)
assert done.returncode == 0, done.stderr
assert not log.exists(), "別のマシンで open を呼んだ"
requests = Path(os.environ["HOME"]) / show["REQUESTS"]
request = json.loads(requests.read_text().strip())
assert request["cwd"] == os.path.realpath(folder), request
assert request["url"].startswith("http://localhost:") and request["url"].endswith("/my%20file.txt"), request
assert get(request["url"], "bytes=1-3")[1] == b"bcd", "書いた URL からファイルを読めない"
Path(folder, "secret.env").write_text("KEY=1")
base = request["url"].rsplit("/", 1)[0]
assert get(base + "/secret.env")[0] == 404, "見せたファイルの隣のファイルを返した"
assert get(base + "/")[0] == 404, "ファイルを見せただけで、ディレクトリの一覧を返した"

assert (requests.stat().st_mode & 0o777, requests.parent.stat().st_mode & 0o777) == (0o600, 0o700), "合言葉の入ったファイルを、ほかのユーザーが読める"

# cmux を起動し直すと、前の cmux が起こした常駐は操作を受けてもらえなくなる。持ち主の cmux が終わったら、
# 接続を切って終わる（接続先につながっていないあいだも見張る）
from unittest.mock import patch
class Stream:
    ended = False
    def terminate(self):
        self.ended = True
left, stream, lives = [], Stream(), iter([True, True, False])
with patch.dict(show["watch_owner"].__globals__, alive=lambda pid: next(lives)):
    show["watch_owner"](4242, {"stream": stream}, pause=0, leave=left.append)
assert stream.ended and left == [0] and next(lives, None) is None, "持ち主の cmux が終わっても、常駐が残る"
left = []
with patch.dict(show["watch_owner"].__globals__, alive=lambda pid: False):
    show["watch_owner"](4242, {}, pause=0, leave=left.append)
assert left == [0], "接続先につながっていないあいだに cmux が終わると、常駐が残る"
# 錠には持ち主の cmux を書く。同じ cmux のものが動いていれば譲り、前の cmux のものが終わるのは待って引き継ぐ
import fcntl, threading, time
lock_path = Path(show["LOCK"])
lock_path.parent.mkdir(parents=True, exist_ok=True)
held = open(lock_path, "a+")
fcntl.flock(held, fcntl.LOCK_EX)
held.write("111"); held.flush()
assert show["take_lock"](111, wait=3, pause=0) is None, "同じ cmux の常駐が、もう 1 つ起きた"
threading.Timer(0.3, held.close).start()
mine = show["take_lock"](222, wait=20, pause=0.1)
assert mine is not None and lock_path.read_text() == "222", "前の cmux の常駐が終わっても、引き継がない"
mine.close()
# 読めない文字の混じった行で、常駐を終わらせない
assert show["open_here"]("box", "\udcff not json") is False

# 手元の常駐は、接続先が書いた URL を、その接続先のワークスペースのブラウザで開く
pick = show["workspace_for"]
spaces = json.loads(subprocess.run(["cmux", "workspace", "list", "--json"], capture_output=True, text=True).stdout)["workspaces"]
assert pick(spaces, "box", "/far/app/pkg/src") == "workspace:3", "いちばん近い場所のワークスペースを選ばない"
assert pick(spaces, "box", "/far/app") == "workspace:2"
assert pick(spaces, "box", "/elsewhere") in ("workspace:2", "workspace:3"), "場所が合わなくても、接続先のワークスペースで開く"
assert pick(spaces, "nobody", "/far/app") is None, "つないでいない接続先のものを、ほかのワークスペースで開いた"
Path(os.environ["SHOW_FEED"]).write_text(
    json.dumps({"url": "http://localhost:5000/tok-en_1AAAAAAAAAAAAAA/a%20b.png", "cwd": "/far/app/pkg"}) + "\n"
    + "not json\n"
    + json.dumps({"url": "https://example.com/", "cwd": "/far/app"}) + "\n")
show["listen"]("box", once=True)
assert log.read_text().split("\n")[:-1] == ["browser", "open", "http://localhost:5000/tok-en_1AAAAAAAAAAAAAA/a%20b.png", "--workspace", "workspace:3"], log.read_text()
# 前に show で開いたブラウザがあれば、分割を増やさずに、そこへ出す
Path(os.environ["SHOW_TREE"]).write_text(json.dumps({"windows": [{"workspaces": [{"panes": [{"surfaces": [
    {"ref": "surface:7", "type": "terminal", "url": None},
    {"ref": "surface:8", "type": "browser", "url": "http://localhost:3000/dashboard/settings"},
    {"ref": "surface:9", "type": "browser", "url": "http://localhost:4000/old-tokAAAAAAAAAAAAAAA/x.png"},
]}]}]}]}))
log.unlink()
Path(os.environ["SHOW_FEED"]).write_text(json.dumps({"url": "http://localhost:5000/tokAAAAAAAAAAAAAAAAAAA/b.png", "cwd": "/far/app"}) + "\n")
show["listen"]("box", once=True)
assert log.read_text().split("\n")[:-1] == ["browser", "surface:9", "navigate", "http://localhost:5000/tokAAAAAAAAAAAAAAAAAAA/b.png"] * 2, f"やり直しを求められたら、分割を増やさずにやり直す: {log.read_text()}"
ssh = Path(str(log) + ".ssh").read_text()
assert "box" in ssh and "tail -n 0 -F .cache/show/requests" in ssh, ssh
print("ok")
PY

echo "== 別のマシンへ、フォルダを写し続ける =="
cat > "$STUB/rsync" <<'RSYNC'
#!/bin/sh
printf '%s\n' "$@" >> "$RSYNC_LOG"
echo "@@end" >> "$RSYNC_LOG"
[ -e "$RSYNC_FAIL" ] && exit 12
[ -e "$RSYNC_FAIL.partial" ] && exit 23
exit 0
RSYNC
cat > "$STUB/ssh" <<'SSH'
#!/bin/sh
printf '%s\n' "$@" > "$RSYNC_LOG.ssh"
cat > "$RSYNC_LOG.removed"
[ -e "$RSYNC_FAIL" ] && exit 255
exit 0
SSH
chmod +x "$STUB/rsync" "$STUB/ssh"
/usr/bin/python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' remote/mirror.py || die "remote/mirror.py が Python として読めない"
mkdir -p "$TMP/mhome/Pictures/Screenshots" "$TMP/mhome/Downloads"
HOME="$TMP/mhome" PATH="$STUB:$SAFE_PATH" RSYNC_LOG="$TMP/rsync.log" RSYNC_FAIL="$TMP/rsync.fail" /usr/bin/python3 - <<'PY'
import os
import runpy
from pathlib import Path

m = runpy.run_path("remote/mirror.py")
home = Path(os.environ["HOME"])
log = Path(os.environ["RSYNC_LOG"])
fail = Path(os.environ["RSYNC_FAIL"])

def runs():
    text = log.read_text() if log.exists() else ""
    return [block.split("\n") for block in text.split("@@end\n") if block.strip()]

def clean(lines):
    return [line for line in lines if line]

state = {}
m["step"](state, "box", now=1000)
calls = [clean(c) for c in runs()]
assert len(calls) == 2, f"最初は 2 つのフォルダを写す: {calls}"
shots = calls[0]
assert shots[-2:] == [str(home / "Pictures/Screenshots") + "/", "box:Pictures/Screenshots/"], shots
assert "-a" in shots and "--delete" not in shots, "向こうで作られたファイルを消さない"
assert "*.crdownload" in shots, "ダウンロードの途中のファイルを写さない"
assert any("BatchMode=yes" in a for a in shots), "パスワードを聞かれる接続先で止まらない"
assert calls[1][-1] == "box:Downloads/", calls[1]

log.unlink()
m["step"](state, "box", now=1003)
assert runs() == [], "変わっていなければ写さない"

(home / "Pictures/Screenshots/a b.png").write_text("x")
m["step"](state, "box", now=1006)
calls = [clean(c) for c in runs()]
assert len(calls) == 1 and calls[0][-1] == "box:Pictures/Screenshots/", f"変わったフォルダだけを写す: {calls}"

log.unlink()
m["step"](state, "box", now=1006 + m["FULL_SECONDS"])
assert len(runs()) == 2, "奥のフォルダの変更を拾うために、ときどき全部を写す"

# 失敗したら、次の回にやり直す
log.unlink()
fail.write_text("")
(home / "Downloads/new.txt").write_text("x")
m["step"](state, "box", now=1310)
assert len(runs()) == 1
m["step"](state, "box", now=1313)
assert len(runs()) == 2, "失敗したフォルダをやり直さない"
fail.unlink()
m["step"](state, "box", now=1316)
log.unlink()
m["step"](state, "box", now=1319)
assert runs() == [], "通ったあとは、変わるまで写さない"

# こちらで消したファイルは、送ったものだけを向こうでも消す
removed = Path(os.environ["RSYNC_LOG"] + ".removed")
state = {}
(home / "Downloads/sub").mkdir()
(home / "Downloads/sub/deep file.txt").write_text("x")
(home / "Downloads/keep.txt").write_text("x")
m["step"](state, "box", now=9000)
assert not removed.exists(), "消えたファイルが無いのに、向こうで消そうとした"
(home / "Downloads/sub/deep file.txt").unlink()
(home / "Downloads/sub").rmdir()
(home / "Downloads/new.txt").unlink()
m["step"](state, "box", now=9003)
import json
asked = json.loads(removed.read_text())
gone = sorted(one[0] for one in asked)
assert gone == ["new.txt", "sub", "sub/deep file.txt"], f"こちらで消したものだけを消す: {gone}"
assert [one[1:] for one in asked if one[0] == "sub"] == [[None, None]], asked
assert all(isinstance(one[1], int) and isinstance(one[2], int) for one in asked if one[0] != "sub"), f"送ったときの大きさと時刻を添える: {asked}"
ssh_args = Path(os.environ["RSYNC_LOG"] + ".ssh").read_text()
assert "box" in ssh_args and "Downloads" in ssh_args, ssh_args
removed.unlink()
m["step"](state, "box", now=9006)
assert not removed.exists(), "一度消したものを、もう一度消そうとした"
# 覚えは常駐をまたいで残る
(home / "Downloads/keep.txt").unlink()
m["step"]({}, "box", now=9009)
assert [one[0] for one in json.loads(removed.read_text())] == ["keep.txt"], "起こし直すと、送ったものを忘れる"
# 大文字と小文字だけを変えた名前は、向こうでは同じファイル。古い名前を消すと、送ったばかりのものが消える
removed.unlink()
(home / "Downloads/Case.pdf").write_text("x")
m["step"]({}, "box", now=9012)
(home / "Downloads/Case.pdf").rename(home / "Downloads/case.pdf")
m["step"]({}, "box", now=9015)
assert not removed.exists(), f"名前の大文字と小文字を変えただけのファイルを消そうとした: {removed.read_text()}"
# 読めないファイルが 1 つあるだけ（rsync の 23）で、止まらない
partial = Path(os.environ["RSYNC_FAIL"] + ".partial")
partial.write_text("")
state23 = {}
(home / "Downloads/after-partial.txt").write_text("x")
m["step"](state23, "box", now=9016)
assert "Downloads" in state23, "一部を送れなかっただけで、失敗と見なして送り直し続ける"
partial.unlink()
(home / "Downloads/after-partial.txt").unlink()
m["step"]({}, "box", now=9017)
assert [one[0] for one in json.loads(removed.read_text())] == ["after-partial.txt"]
removed.unlink()
# 読めないフォルダの中身は「消えた」のではない。向こうの写しを消さない
(home / "Downloads/locked").mkdir()
(home / "Downloads/locked/inside.txt").write_text("x")
m["step"]({}, "box", now=9017.2)
(home / "Downloads/locked").chmod(0)
try:
    m["step"]({}, "box", now=9017.4)
    assert not removed.exists(), f"読めなくなったフォルダの中身を、向こうで消そうとした: {removed.read_text()}"
finally:
    (home / "Downloads/locked").chmod(0o755)
(home / "Downloads/locked/inside.txt").unlink()
(home / "Downloads/locked").rmdir()
m["step"]({}, "box", now=9017.6)
assert sorted(one[0] for one in json.loads(removed.read_text())) == ["locked", "locked/inside.txt"], "読めるようになったあと、消したものが伝わらない"
removed.unlink()
# 接続先ごとに覚える。別の接続先に、送っていないものを消させない
(home / "Downloads/case.pdf").unlink()
m["step"]({}, "other", now=9018)
assert not removed.exists(), "別の接続先へ送ったものを、この接続先で消そうとした"
m["step"]({}, "box", now=9021)
removed.unlink()

# 向こうで流す削除の実物。送ったときのままのファイルだけを消す
import shutil, subprocess, tempfile
far = Path(tempfile.mkdtemp(dir=home))
box = far / "Downloads"
(box / "d").mkdir(parents=True)
(far / "outside").mkdir()
def put(path, text, mtime):
    path.write_text(text)
    os.utime(path, (mtime, mtime))
put(box / "same.txt", "abc", 1000)
put(box / "remade.txt", "abcdef", 2000)      # 向こうのエージェントが、同じ名前で作り直した
put(box / "touched.txt", "abc", 3000)        # 大きさは同じで、書き直された
put(box / "d/in.txt", "abc", 1000)
put(far / "outside/victim.txt", "abc", 1000)
(box / "link").symlink_to(far / "outside")   # 向こうで、フォルダをリンクに置き換えた
(box / "full").mkdir()
put(box / "full/theirs.txt", "x", 1)
ask = [["d/in.txt", 3, 1000], ["same.txt", 3, 1000], ["remade.txt", 3, 1000], ["touched.txt", 3, 1000],
       ["link/victim.txt", 3, 1000], ["../outside/victim.txt", 3, 1000], [str(far / "outside/victim.txt"), 3, 1000],
       ["d", None, None], ["full", None, None], ["link", None, None], ["missing", 1, 1]]
done = subprocess.run(["/usr/bin/python3", "-c", m["REMOVER"], "Downloads"], input=json.dumps(ask).encode(),
                      env={**os.environ, "HOME": str(far)}, capture_output=True)
assert done.returncode == 0, done.stderr
left = sorted(str(p.relative_to(far)) for p in far.rglob("*") if p.relative_to(far).parts[0] != "Library")  # Python の置くキャッシュ
assert left == ["Downloads", "Downloads/full", "Downloads/full/theirs.txt", "Downloads/link", "Downloads/remade.txt",
                "Downloads/touched.txt", "outside", "outside/victim.txt"], f"消してよいもの以外を消した、または消し残した: {left}"
shutil.rmtree(far)

# 無いフォルダは飛ばす
import shutil
shutil.rmtree(home / "Downloads")
log.unlink()
m["step"]({}, "box", now=1)
assert all(clean(c)[-1] != "box:Downloads/" for c in runs()), "無いフォルダを写そうとした"
print("ok")
PY

echo "== サイドバーの、別のマシンの状態 =="
cat > "$STUB/ssh" <<'SSH'
#!/bin/sh
printf '%s\n' "$@" > "$SSH_LOG"
cat > "$SSH_LOG.stdin"
case "$SSH_MODE" in
    ok) echo '{"cpu":{"pct":7},"git":{"/home/u/my app":["feat",true],"/home/u/lib":["main",false]}}' ;;
    broken) echo 'not json' ;;
    *) exit 255 ;;
esac
SSH
cat > "$STUB/df" <<'DF'
#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity iused ifree %%iused Mounted on\n/dev/disk3s5 1000 120 250 33%% 1 2 0%% /System/Volumes/Data\n'
DF
chmod +x "$STUB/ssh" "$STUB/df"
HOME="$TMP" PATH="$STUB:$SAFE_PATH" SSH_LOG="$TMP/ssh.log" /usr/bin/python3 - <<'PY'
import json
import os
import runpy
import subprocess
from pathlib import Path
from unittest.mock import patch

feed = runpy.run_path("cmux/sidebar-feed.py")
status = feed["remote_status"]
g = status.__globals__
listing = {"workspaces": [
    {"id": "AA", "current_directory": "/home/u/my app", "remote": {"destination": "box"}},
    {"id": "BB", "current_directory": "/home/u/lib", "remote": {"destination": "other"}},
    {"id": "CC", "current_directory": "/home/u/lib", "remote": {"destination": None}},
    {"id": "DD", "current_directory": "/home/u/gone", "remote": {"destination": "box"}},
]}
original_sh = g["sh"]

def sh(*cmd, **kwargs):
    if cmd[0] == g["CMUX"]:
        return json.dumps(listing)
    return original_sh(*cmd, **kwargs)

log = Path(os.environ["SSH_LOG"])
with patch.dict(g, sh=sh):
    os.environ["SSH_MODE"] = "ok"
    # ブランチは、その接続先につないでいるワークスペースの分だけを、ワークスペースの ID（小文字）で渡す
    assert status("box") == {"name": "box", "up": True, "cpu": {"pct": 7}, "git": {"aa": ["feat", True]}}, status("box")
    args = log.read_text().splitlines()
    # 向こうでは、このファイルそのものを標準入力から流す。場所は 1 つずつ引用して渡す
    assert args[-2:] == ["box", "/usr/bin/python3 - --probe /home/u/gone '/home/u/my app'"], args[-2:]
    assert "BatchMode=yes" in args, "パスワードを聞かれて止まりうる"
    assert Path(str(log) + ".stdin").read_text() == Path("cmux/sidebar-feed.py").read_text(), "向こうで流すものが違う"
    # つながらない、読めない返事のときは、止まっていると伝える（表示から消さない）
    for mode in ("down", "broken"):
        os.environ["SSH_MODE"] = mode
        assert status("box") == {"name": "box", "up": False}, mode
    with patch("subprocess.run", side_effect=subprocess.TimeoutExpired("ssh", 1)):
        assert status("box") == {"name": "box", "up": False}, "時間切れ"

# 向こうで集める値
assert feed["disk"]() == {"pct": 75}, feed["disk"]()
repo = Path(os.environ["HOME"]) / "probe-repo"
repo.mkdir()
subprocess.run(["git", "-C", str(repo), "init", "-q", "-b", "feat/x"], check=True)
assert feed["git_state"](str(repo)) == ["feat/x", False], feed["git_state"](str(repo))
(repo / "a").write_text("a")
assert feed["git_state"](str(repo)) == ["feat/x", True], "コミットしていない変更に気づかない"
assert feed["git_state"](os.environ["HOME"] + "/nowhere") is None
ticks = iter([("en0", 1000, 500), ("en0", 3000, 1000)])
agents = [{"phase": "busy"}, {"phase": "idle"}, {"phase": "waiting"}]
containers = {"n": 2, "cpu": 5, "mem": 300, "cap": 8000, "top": [["a", 2, 300]], "more": 0, "disk": None}
with patch.dict(g, counters=lambda: next(ticks), cpu=lambda cores: {"pct": 3}, memory=lambda total: {"pct": 40},
                agent_states=lambda: agents, docker_usage=lambda disk=True, patience=None: dict(containers)), \
     patch("time.sleep"), patch("time.time", side_effect=[10.0, 12.0]):
    found = feed["probe"]([str(repo), "/nowhere"])
assert found == {"cpu": {"pct": 3}, "mem": {"pct": 40}, "disk": {"pct": 75}, "net": {"down": 8000, "up": 2000},
                 "agents": {"run": 1, "all": 3}, "docker": {"n": 2, "cpu": 5, "mem": 300, "cap": 8000},
                 "git": {str(repo): ["feat/x", True]}}, found

# 向こうの Docker が固まっていても、ほかの値は返す（ここで落ちると、マシンごと止まっているように見える）
def hung(disk=True, patience=None):
    raise subprocess.TimeoutExpired("docker", 1)
ticks = iter([("en0", 1000, 500), ("en0", 3000, 1000)])
with patch.dict(g, counters=lambda: next(ticks), cpu=lambda cores: {"pct": 3}, memory=lambda total: {"pct": 40},
                agent_states=lambda: None, docker_usage=hung), \
     patch("time.sleep"), patch("time.time", side_effect=[10.0, 12.0]):
    found = feed["probe"]([])
assert found["cpu"] == {"pct": 3} and "docker" not in found, found
# 向こうでは、手元から待つ長さ（REMOTE_TIMEOUT）より短く諦める
waits = []
def slow(cmd, **kwargs):
    waits.append(kwargs.get("timeout"))
    raise subprocess.TimeoutExpired(cmd, kwargs.get("timeout"))
with patch("shutil.which", return_value="/bin/docker"), patch("subprocess.run", side_effect=slow):
    try:
        feed["docker_usage"](disk=False, patience=feed["PROBE_PATIENCE"])
    except subprocess.TimeoutExpired:
        pass
assert waits == [feed["PROBE_PATIENCE"]] and 2 * feed["PROBE_PATIENCE"] + 5 < feed["REMOTE_TIMEOUT"], waits
# 状態を見るだけの git は、エージェントの git と錠を取り合わない
seen = []
with patch.dict(g, sh=lambda *cmd, **kwargs: seen.append(cmd) or "x\n"):
    feed["git_state"]("/somewhere")
assert all("--no-optional-locks" in cmd for cmd in seen), seen
# 切れた接続を使い回し続けない
assert "ServerAliveInterval=5" in feed["SSH_OPTIONS"], feed["SSH_OPTIONS"]

# 接続先を決めてあるマシンでだけ、説明文に載せる
notes = []
class Now:
    def __init__(self, collect, *args, **kwargs):
        self.collect = collect
    def run(self):
        pass
    def latest(self):
        return self.collect()

def write(*cmd, **kwargs):
    if cmd[0] == g["CMUX"]:
        notes.append(json.loads(cmd[-1][len("@sys "):]))
        return "ok"
    return "1"

def collect():
    with patch.dict(g, sh=write, Feed=Now, cmux_pid=lambda: 1, take_lock=lambda host: True, carrier=lambda: (True, "anchor"),
                    alive=lambda host: not notes, counters=lambda: None, battery=lambda: None, cpu=lambda cores: None,
                    memory=lambda total: None, tty_workspaces=lambda: None, agent_ports=lambda: None, agent_states=lambda: None,
                    github_counts=lambda: None, docker_usage=lambda: None, remote_status=lambda host: {"name": host, "up": True}), \
         patch("threading.Thread.start"), patch("time.sleep"):
        g["main"]()
    return notes.pop()

os.environ.pop("REMOTE_DEV_HOST", None)
assert "remote" not in collect(), "接続先が無いのに載せた"
os.environ["REMOTE_DEV_HOST"] = "box"
assert collect().get("remote") == {"name": "box", "up": True}, "接続先の状態が説明文に載らない"
PY
rm "$STUB/ssh" "$STUB/df"

if command -v node >/dev/null 2>&1; then
    node scripts/test-fleet.js
fi

echo "== 誤操作防止 =="
zsh -f scripts/test-guards.zsh .zshrc
zsh -f scripts/test-remote.zsh .zshrc < /dev/null

echo "== つながれた側のマシンの印 =="
# シェルのプロンプトと Claude Code のステータスラインは、SSH でつながれた側でだけ、ホスト名を先頭に出す
badge_home="$TMP/badge"
mkdir -p "$badge_home"
prompt_of() {
    env -i HOME="$badge_home" PATH="$SAFE_PATH" "$@" zsh -f -c '
        prompt-pwd() { print -n "~/here"; }
        source "$1"; print -P -- "$PS1" | sed "s/$(printf "\\033")\\[[0-9;]*m//g"' zsh "$ROOT/.tachibanayu24.zsh-theme"
}
host="$(zsh -f -c 'print -P %m')"
[ "$(prompt_of SSH_CONNECTION=x | sed -n 2p)" = " $host  ~/here" ] || die "つながれた側のプロンプトにホスト名が無い: $(prompt_of SSH_CONNECTION=x)"
[ "$(prompt_of | sed -n 2p)" = "~/here" ] || die "手元のプロンプトが変わった: $(prompt_of)"
status_of() {
    echo '{"cwd":"/tmp/work","model":{"display_name":"M"}}' |
        env -i HOME="$badge_home" PATH="$SAFE_PATH:$(dirname "$(command -v jq)")" "$@" /bin/bash "$ROOT/claude/statusline.sh" | sed $'s/\033\\[[0-9;]*m//g'
}
case "$(status_of SSH_CONNECTION=x)" in " $(hostname -s)  M · "*work) ;; *) false ;; esac || die "つながれた側のステータスラインにホスト名が無い: $(status_of SSH_CONNECTION=x)"
case "$(status_of)" in "M · "*work) ;; *) false ;; esac || die "手元のステータスラインが変わった: $(status_of)"
echo "ok"

echo "== 新しい HOME への導入 =="
for mode in desktop headless; do
    home="$TMP/fresh-$mode"
    flags=()
    [ "$mode" = headless ] && flags=(--headless)
    mkdir -p "$home/Library/Application Support/Code/User" "$home/.claude"
    echo "previous zshrc" > "$home/.zshrc"
    echo "previous claude" > "$home/.claude/CLAUDE.md"

    install "$home" ${flags[@]+"${flags[@]}"} > "$TMP/first.log"

    for f in .zshrc .zimrc .tachibanayu24.zsh-theme .gitconfig; do
        assert_link "$home/$f" "$ROOT/$f"
    done
    assert_link "$home/.config/nvim" "$ROOT/nvim"
    # エージェントへの指示は、どのマシンにも入る
    assert_link "$home/.codex/AGENTS.md" "$ROOT/agents/AGENTS.md"
    assert_link "$home/.gemini/GEMINI.md" "$ROOT/agents/AGENTS.md"
    assert_link "$home/.claude/CLAUDE.md" "$ROOT/agents/AGENTS.md"
    assert_link "$home/.claude/statusline.sh" "$ROOT/claude/statusline.sh"
    assert_link "$home/.claude/settings.json" "$ROOT/claude/settings.json"
    assert_link "$home/.claude/hooks/rm-rewrite.mjs" "$ROOT/claude/hooks/rm-rewrite.mjs"
    assert_link "$home/.claude/hooks/chrome-profile.mjs" "$ROOT/claude/hooks/chrome-profile.mjs"
    assert_link "$home/.codex/hooks.json" "$ROOT/codex/hooks.json"
    assert_link "$home/.claude/skills/local-cleanup" "$ROOT/agents/skills/local-cleanup"
    assert_link "$home/.agents/skills/local-cleanup" "$ROOT/agents/skills/local-cleanup"
    assert_link "$home/.local/bin/show" "$ROOT/remote/show"
    assert_link "$home/.local/bin/agent-sessions" "$ROOT/remote/agent-sessions"
    assert_link "$home/.local/bin/remote-tidy" "$ROOT/remote/tidy"
    [ "$(sort "$home/.codex/config.toml")" = "$(printf '%s\n' 'model = "gpt-6.3-astra"' 'model_reasoning_effort = "medium"' 'personality = "pragmatic"' 'project_doc_fallback_filenames = ["CLAUDE.md"]')" ] || die "Codex の設定が入っていない: $mode"
    grep -rqx "previous zshrc" "$home/.dotfiles-backup" || die "既存の .zshrc が退避されていない: $mode"
    grep -rqx "previous claude" "$home/.dotfiles-backup" || die "既存の CLAUDE.md が退避されていない: $mode"

    if [ "$mode" = desktop ]; then
        assert_link "$home/.config/ghostty" "$ROOT/ghostty"
        assert_link "$home/.config/cmux/cmux.json" "$ROOT/cmux/cmux.json"
        assert_link "$home/.config/cmux/dock.json" "$ROOT/cmux/dock.json"
        assert_link "$home/.config/cmux/dock-control" "$ROOT/cmux/dock-control"
        assert_link "$home/.config/cmux/sidebars/fleet.js" "$ROOT/cmux/sidebars/fleet.js"
        assert_link "$home/.config/cmux/sidebar-feed.py" "$ROOT/cmux/sidebar-feed.py"
        assert_link "$home/.config/remote/mirror.py" "$ROOT/remote/mirror.py"
        assert_link "$home/.config/karabiner/karabiner.json" "$ROOT/karabiner/karabiner.json"
        # 空白を含むパス
        assert_link "$home/Library/Application Support/Code/User/settings.json" "$ROOT/vscode/settings.json"
    else
        [ ! -e "$home/.config/ghostty" ] || die "--headless で GUI の設定が入った"
        [ ! -e "$home/.config/cmux" ] || die "--headless で GUI の設定が入った"
        [ ! -e "$home/.config/karabiner" ] || die "--headless で GUI の設定が入った"
        [ ! -e "$home/Library/Application Support/Code/User/settings.json" ] || die "--headless で VSCode の設定が入った"
    fi

    # 2 回目は HOME の中身が 1 つも変わらない
    snapshot "$home" > "$TMP/before.txt"
    install "$home" ${flags[@]+"${flags[@]}"} > "$TMP/second.log"
    snapshot "$home" > "$TMP/after.txt"
    diff "$TMP/before.txt" "$TMP/after.txt" > /dev/null || { diff "$TMP/before.txt" "$TMP/after.txt" || true; die "2 回目の実行で HOME が変わった: $mode"; }
    echo "ok: $mode"
done

echo "== Docker Desktop のメモリ =="
# 実機のメモリと Docker Desktop の有無に左右されないよう、sysctl と pgrep を偽物にする
docker_stub="$TMP/docker-stub"
mkdir -p "$docker_stub"
printf '#!/bin/sh\necho "${FAKE_MEMSIZE}"\n' > "$docker_stub/sysctl"
printf '#!/bin/sh\n[ "${FAKE_DOCKER_RUNNING:-0}" = 1 ]\n' > "$docker_stub/pgrep"
chmod +x "$docker_stub/sysctl" "$docker_stub/pgrep"
docker_install() { # HOME 実メモリ(GiB) 動いているか [引数...]
    local home="$1" gib="$2" running="$3"; shift 3
    HOME="$home" PATH="$docker_stub:$SAFE_PATH" FAKE_MEMSIZE=$((gib * 1024 * 1024 * 1024)) FAKE_DOCKER_RUNNING="$running" \
        /bin/bash "$ROOT/install.sh" --no-brew "$@"
}
memory_of() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("MemoryMiB", "none"))' "$1"; }
for case in 32:16384 16:8192 64:16384 8:4096; do
    home="$TMP/docker-${case%%:*}"
    settings="$home/Library/Group Containers/group.com.docker/settings-store.json"
    mkdir -p "$(dirname "$settings")"
    echo '{"AutoStart": false, "SettingsVersion": 43}' > "$settings"
    docker_install "$home" "${case%%:*}" 0 > /dev/null 2>&1 || die "install.sh が失敗した: ${case%%:*} GiB"
    [ "$(memory_of "$settings")" = "${case##*:}" ] || die "実メモリ ${case%%:*} GiB で $(memory_of "$settings") MiB（期待 ${case##*:}）"
    [ "$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["SettingsVersion"])' "$settings")" = 43 ] || die "ほかの設定が消えた"
done
# 決まっている値は、計算と違っていても変えない
home="$TMP/docker-32"
settings="$home/Library/Group Containers/group.com.docker/settings-store.json"
echo '{"MemoryMiB": 24576}' > "$settings"
docker_install "$home" 32 0 > "$TMP/docker.log" 2>&1 || die "install.sh が失敗した"
[ "$(memory_of "$settings")" = 24576 ] || die "手で決めたメモリを書き換えた"
grep -q "✓ Docker Desktop のメモリ（24576 MiB）" "$TMP/docker.log" || die "今の値を表示していない"
# 動いているあいだは書き換えず、残っていることを終了コードで伝える
echo '{"AutoStart": false}' > "$settings"
if docker_install "$home" 32 1 > "$TMP/docker.log" 2>&1; then
    die "Docker Desktop が動いていて入れられなかったのに、終了コードが 0"
fi
[ "$(memory_of "$settings")" = none ] || die "Docker Desktop が動いているあいだに設定を書き換えた"
grep -q "Docker Desktop を終了してから流し直すと 16384 MiB になる" "$TMP/docker.log" || die "残っている操作を伝えていない"
# 設定が無い（まだ起動していない）、--headless、--check、--dry-run では触らない
rm "$settings"
docker_install "$home" 32 0 > "$TMP/docker.log" 2>&1 || die "設定が無いだけで失敗した"
[ ! -e "$settings" ] || die "無い設定を作った"
grep -q "Docker Desktop を一度起動してから流し直す" "$TMP/docker.log" || die "起動が要ることを伝えていない"
for flag in --headless --check --dry-run; do
    echo '{"AutoStart": false}' > "$settings"
    docker_install "$home" 32 0 "$flag" > /dev/null 2>&1 || die "install.sh が失敗した: $flag"
    [ "$(memory_of "$settings")" = none ] || die "$flag で Docker Desktop の設定を書き換えた"
done
echo "ok"

echo "== --check は食い違いを見つけ、何も変えない =="
home="$TMP/fresh-headless"
install "$home" --headless --check > /dev/null
# アプリがリンクを実ファイルに置き換えた状況
rm "$home/.claude/CLAUDE.md"
echo "added by a tool" > "$home/.claude/CLAUDE.md"
rm "$home/.gitconfig"
snapshot "$home" > "$TMP/before.txt"
if HOME="$home" PATH="$SAFE_PATH" /bin/bash "$ROOT/install.sh" --headless --check > "$TMP/check.log" 2>&1; then
    die "食い違いがあるのに --check の終了コードが 0"
fi
snapshot "$home" > "$TMP/after.txt"
diff "$TMP/before.txt" "$TMP/after.txt" > /dev/null || die "--check が HOME を変えた"
grep -q "実ファイルになっている: $home/.claude/CLAUDE.md" "$TMP/check.log" || die "実ファイルへの置き換わりを報告していない"
grep -q "リンクが無い: $home/.gitconfig" "$TMP/check.log" || die "無くなったリンクを報告していない"
# 流し直すと、書き足された内容は退避され、リンクに戻る
install "$home" --headless > /dev/null
grep -rqx "added by a tool" "$home/.dotfiles-backup" || die "実ファイルに書かれた内容が退避されていない"
install "$home" --headless --check > /dev/null
echo "ok"

echo "== cmux が記録した承認を消さない =="
home="$TMP/fresh-desktop"
config="$home/.config/cmux/cmux.json"
approve() { # cmux と同じように、リンクを、承認を書き足した実ファイルに置き換える
    /usr/bin/python3 - "$ROOT/cmux" "$config" "$1" <<'PY'
import json, os, runpy, sys
settings = runpy.run_path(sys.argv[1] + "/merge-config.py")["load"](sys.argv[1] + "/cmux.json")
settings["terminal"]["resumeCommands"] = [{"id": "approved"}]
settings["terminal"].update(json.loads(sys.argv[3]))
os.remove(sys.argv[2])
json.dump(settings, open(sys.argv[2], "w"))
PY
}
approved() { grep -q '"approved"' "$config" && [ ! -L "$config" ]; }
approve '{}'
cp "$config" "$TMP/cmux-before.json"
install "$home" --check > /dev/null || die "承認だけの違いを、食い違いとして報告した"
install "$home" > /dev/null
cmp -s "$config" "$TMP/cmux-before.json" || die "承認だけが違う cmux.json を書き換えた"
approve '{"stale": true}'
if HOME="$home" PATH="$SAFE_PATH" /bin/bash "$ROOT/install.sh" --check > "$TMP/cmux.log" 2>&1; then
    die "リポジトリと違う cmux.json を、--check が見逃した"
fi
approved && grep -q '"stale"' "$config" || die "--check が cmux.json を書き換えた"
install "$home" > /dev/null
approved || die "cmux の承認が消えた"
! grep -q '"stale"' "$config" || die "cmux.json がリポジトリの設定にそろっていない"
grep -rq '"stale"' "$home/.dotfiles-backup" || die "元の cmux.json が退避されていない"
install "$home" --check > /dev/null || die "そろえた直後の cmux.json を、食い違いとして報告した"
echo "ok"

echo "== Codex の設定は、無い項目だけを足す =="
home="$TMP/codex"
config="$home/.codex/config.toml"
mkdir -p "$home/.codex"
# 表の中にある同じ名前の項目は、全体の設定ではない
printf 'model = "x"\n\n[other]\nproject_doc_fallback_filenames = ["A.md"]\n' > "$config"
chmod 600 "$config"
cp "$config" "$TMP/codex-before.toml"
for flag in --check --dry-run; do
    HOME="$home" PATH="$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew --headless "$flag" > "$TMP/codex.log" 2>&1 || true
    cmp -s "$config" "$TMP/codex-before.toml" || die "$flag で Codex の設定を書き換えた"
    [ "$flag" != --check ] || grep -q "Codex の設定に項目が無い" "$TMP/codex.log" || die "--check が、足りない Codex の設定を報告していない"
done
install "$home" --headless > /dev/null
grep -qx 'project_doc_fallback_filenames = \["CLAUDE.md"\]' "$config" || die "Codex の設定を足していない"
grep -qx 'model_reasoning_effort = "medium"' "$config" || die "Codex の推論の強さを足していない"
# 手で決めたモデルは変えず、足した行のほかは元のまま
[ "$(grep -c '^model = ' "$config")" = 1 ] || die "手で決めた Codex のモデルに、別の行を足した"
tail -n +4 "$config" | cmp -s - "$TMP/codex-before.toml" || die "Codex のほかの設定が変わった"
[ "$(stat -f %Lp "$config")" = 600 ] || die "Codex の設定の権限が変わった"
# 手で決めた値は変えない
printf '%s\n' 'project_doc_fallback_filenames = ["TEAM.md"]' 'model = "mine"' 'model_reasoning_effort = "high"' 'personality = "friendly"' > "$config"
cp "$config" "$TMP/codex-mine.toml"
install "$home" --headless > /dev/null
cmp -s "$config" "$TMP/codex-mine.toml" || die "手で決めた Codex の設定を書き換えた"
# 設定が無いマシンでは、モデルも足す
rm "$config"
install "$home" --headless > /dev/null
grep -qx 'model = "gpt-6.3-astra"' "$config" || die "Codex のモデルを足していない"
echo "ok"

echo "== 既にあるリンクの保全 =="
home="$TMP/links"
mkdir -p "$home/elsewhere"
echo "other zshrc" > "$home/elsewhere/zshrc"
ln -s "elsewhere/zshrc" "$home/.zshrc"          # 別の場所を指す相対リンク
ln -s "/nonexistent/gitconfig" "$home/.gitconfig"  # 切れたリンク
install "$home" --headless > /dev/null
assert_link "$home/.zshrc" "$ROOT/.zshrc"
assert_link "$home/.gitconfig" "$ROOT/.gitconfig"
bak="$(echo "$home"/.dotfiles-backup/*)"
[ "$(readlink "$bak/.zshrc")" = "elsewhere/zshrc" ] || die "元のリンクが、指す先ごと退避されていない"
[ "$(readlink "$bak/.gitconfig")" = "/nonexistent/gitconfig" ] || die "切れたリンクが退避されていない"
[ "$(cat "$home/elsewhere/zshrc")" = "other zshrc" ] || die "リンクが指していたファイルが変わった"
echo "ok"

echo "== 続けて流しても退避が上書きされない =="
home="$TMP/collision"
mkdir -p "$home"
echo "first" > "$home/.zshrc"
install "$home" --headless > /dev/null
rm "$home/.zshrc"
echo "second" > "$home/.zshrc"                   # アプリがリンクを実ファイルに置き換えた状況
install "$home" --headless > /dev/null
[ "$(ls "$home/.dotfiles-backup" | wc -l | tr -d ' ')" = 2 ] || die "退避先が実行ごとに分かれていない"
grep -rqx "first" "$home/.dotfiles-backup" || die "1 回目の退避が失われた"
grep -rqx "second" "$home/.dotfiles-backup" || die "2 回目の退避が無い"
echo "ok"

echo "== リンクを張れなかったら元に戻す =="
home="$TMP/lnfail"
mkdir -p "$home"
echo "keep me" > "$home/.zshrc"
printf '#!/bin/sh\nexit 1\n' > "$STUB/ln"; chmod +x "$STUB/ln"
if HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew --headless > "$TMP/lnfail.log" 2>&1; then
    die "リンクに失敗したのに終了コードが 0"
fi
rm "$STUB/ln"
[ ! -L "$home/.zshrc" ] && [ "$(cat "$home/.zshrc")" = "keep me" ] || die "失敗した後、元のファイルが戻っていない"
echo "ok"

echo "== リポジトリがホームにある場合 =="
home="$TMP/homerepo"
mkdir -p "$home"
tar cf - --exclude .git . | (cd "$home" && tar xf -)
HOME="$home" PATH="$SAFE_PATH" /bin/bash "$home/install.sh" --no-brew --headless > /dev/null 2> "$TMP/homerepo.err"
[ ! -s "$TMP/homerepo.err" ] || { cat "$TMP/homerepo.err"; die "エラーが出た"; }
[ -f "$home/.zshrc" ] && [ ! -L "$home/.zshrc" ] || die ".zshrc が自分自身へのリンクに置き換わった"
cmp -s "$home/.zshrc" "$ROOT/.zshrc" || die ".zshrc の中身が変わった"
echo "ok"

echo "== dry-run は何も作らず、code も呼ばない =="
home="$TMP/dry"
mkdir -p "$home"
printf '#!/bin/sh\necho called >> "%s/code-called"\n' "$TMP" > "$STUB/code"; chmod +x "$STUB/code"
HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew --dry-run > /dev/null
[ -z "$(ls -A "$home")" ] || die "dry-run がファイルを作った"
[ ! -e "$TMP/code-called" ] || die "dry-run が code コマンドを呼んだ"
echo "ok"

echo "== VSCode 拡張の失敗は終了コードに出る =="
home="$TMP/ext"
mkdir -p "$home"
cat > "$STUB/code" <<'CODE'
#!/bin/sh
[ "$1" = "--list-extensions" ] && exit 0
[ "$2" = "esbenp.prettier-vscode" ] && exit 1
exit 0
CODE
if HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew > "$TMP/ext.log" 2>&1; then
    die "拡張の導入に失敗したのに終了コードが 0"
fi
grep -q "esbenp.prettier-vscode" "$TMP/ext.log" || die "失敗した拡張の名前が出ていない"
if grep -q "✓ VSCode 拡張" "$TMP/ext.log"; then die "失敗したのに成功の表示が出た"; fi
assert_link "$home/.zshrc" "$ROOT/.zshrc"       # 失敗があってもリンクは張り終えている
rm "$STUB/code"
echo "ok"

echo "== 標準入力から流す（curl | bash と同じ形） =="
# 偽の git: clone されたら、このリポジトリの中身を置く
cat > "$STUB/git" <<GIT
#!/bin/sh
case "\$1" in
    --version) echo "git version stub" ;;
    clone) mkdir -p "\$3" && (cd "$ROOT" && tar cf - --exclude .git .) | (cd "\$3" && tar xf -) ;;
    *) exit 1 ;;
esac
GIT
chmod +x "$STUB/git"
home="$TMP/pipe"
mkdir -p "$home"
HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash -s -- --headless --no-brew < install.sh > "$TMP/pipe.log" 2>&1 || { cat "$TMP/pipe.log"; die "標準入力からの実行が失敗した"; }
checkout="$home/Workspace/tachibanayu24/.dotfiles"
assert_link "$home/.zshrc" "$checkout/.zshrc"
assert_link "$home/.claude/CLAUDE.md" "$checkout/agents/AGENTS.md"
[ ! -e "$home/.config/ghostty" ] || die "標準入力からの実行で --headless が引き継がれていない"

# 既に古いバージョンが置かれていたら、それを実行せずに止まる
home="$TMP/pipe-old"
old="$home/Workspace/tachibanayu24/.dotfiles"
mkdir -p "$old"
printf '#!/bin/sh\necho ran >> "%s/old-ran"\n' "$TMP" > "$old/install.sh"; chmod +x "$old/install.sh"
touch "$old/Brewfile"
if HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash -s -- --headless --no-brew < install.sh > "$TMP/pipe-old.log" 2>&1; then
    die "古いバージョンがあるのに終了コードが 0"
fi
[ ! -e "$TMP/old-ran" ] || die "古いバージョンの install.sh を実行した"

# 標準入力からでも --help が出る
HOME="$TMP/pipe" PATH="$SAFE_PATH" /bin/bash -s -- --help < install.sh | grep -q -- "--headless" || die "標準入力からの --help が壊れている"
echo "ok"

echo "== macOS の設定 =="
/bin/bash -n macos/defaults.sh
# 本物の設定を変えないよう、defaults と killall を偽物にする。偽の defaults は値をファイルに持ち、本物と同じ書式で返す
md="$TMP/macos-defaults"
mkdir -p "$md/bin" "$md/db" "$md/home"
cat > "$md/bin/defaults" <<'DEFAULTS'
#!/usr/bin/python3
import os, plistlib, sys
db = os.environ["FAKE_DEFAULTS_DB"]
args = sys.argv[1:]
host = ""
if args[0] == "-currentHost":
    host = "currentHost:"; args = args[1:]
cmd, domain = args[0], args[1]
path = os.path.join(db, host + domain + ".plist")
data = plistlib.load(open(path, "rb")) if os.path.exists(path) else {}
def show(v):
    if isinstance(v, bool): return "1" if v else "0"
    if isinstance(v, float): return ("%g" % v)
    if isinstance(v, list): return "(\n" + ",\n".join('    "%s"' % x for x in v) + "\n)"
    return str(v)
def number(t, v): return int(v) if t == "-int" else float(v)
if cmd == "read":
    if args[2] not in data: sys.exit("The domain/default pair of (%s, %s) does not exist" % (domain, args[2]))
    print(show(data[args[2]]))
elif cmd == "export":
    sys.stdout.buffer.write(plistlib.dumps(data))
elif cmd == "write":
    key, kind, rest = args[2], args[3], args[4:]
    open(os.path.join(db, ".writes"), "a").write(host + domain + " " + key + (" " + rest[0] if kind == "-dict-add" else "") + "\n")
    if kind == "-bool": data[key] = rest[0] == "true"
    elif kind in ("-int", "-float"): data[key] = number(kind, rest[0])
    elif kind == "-string": data[key] = rest[0]
    elif kind == "-array": data[key] = list(rest)
    elif kind == "-dict-add": data.setdefault(key, {})[rest[0]] = plistlib.loads(("<plist version='1.0'>" + rest[1] + "</plist>").encode())
    else: sys.exit("偽の defaults が知らない型: " + kind)
    plistlib.dump(data, open(path, "wb"))
else:
    sys.exit("偽の defaults が知らない使い方: " + cmd)
DEFAULTS
printf '#!/bin/sh\necho "$@" >> "%s/killall.log"\n' "$md" > "$md/bin/killall"
chmod +x "$md/bin/defaults" "$md/bin/killall"
fake_value() { # ドメイン キー... → 偽の defaults が持っている値
    /usr/bin/python3 -c 'import plistlib, sys
v = plistlib.load(open(sys.argv[1] + "/" + sys.argv[2] + ".plist", "rb"))
for k in sys.argv[3:]: v = v[k]
print(v)' "$md/db" "$@"
}
fake_set() { PATH="$md/bin:$SAFE_PATH" FAKE_DEFAULTS_DB="$md/db" defaults write "$@"; rm -f "$md/db/.writes"; }
# 新しいマシンと同じく、ショートカットは既定のまま（どれも入）から始める
fake_set com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 27 '<dict><key>enabled</key><true/></dict>'
fake_set com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 64 '<dict><key>enabled</key><true/></dict>'
macos_defaults() { HOME="$md/home" PATH="$md/bin:$SAFE_PATH" FAKE_DEFAULTS_DB="$md/db" /bin/bash "$ROOT/macos/defaults.sh" "$@"; }

# --check は何も変えずに、違っている設定を並べて 1 で終わる
if macos_defaults --check > "$md/check.log" 2>&1; then die "設定が違うのに --check が 0 で終わった"; fi
grep -q "differs com.apple.dock orientation" "$md/check.log" || { cat "$md/check.log"; die "--check が違いを並べていない"; }
[ ! -e "$md/db/.writes" ] || die "--check が設定を書いた"
[ ! -e "$md/home/Pictures" ] || die "--check がディレクトリを作った"

# 流すと入り、変えたアプリだけを起動し直す
macos_defaults > "$md/apply.log" 2>&1 || { cat "$md/apply.log"; die "macos/defaults.sh が失敗した"; }
[ "$(fake_value com.apple.dock orientation)" = "left" ] || die "Dock の位置が入っていない"
[ "$(fake_value NSGlobalDomain KeyRepeat)" = "2" ] || die "キーリピートが入っていない"
[ "$(fake_value com.apple.dock autohide)" = "True" ] || die "真偽値が入っていない"
[ "$(fake_value NSGlobalDomain AppleLanguages)" = "['en-JP', 'ja-JP']" ] || die "配列が入っていない"
[ "$(fake_value currentHost:com.apple.Spotlight MenuItemHidden)" = "True" ] || die "-currentHost の設定が入っていない"
# Spotlight を呼ぶキー（64）を切る。ほかのキーの割り当ては残す
[ "$(fake_value com.apple.symbolichotkeys AppleSymbolicHotKeys 64 enabled)" = "False" ] || die "Spotlight のショートカットを切っていない"
[ "$(fake_value com.apple.symbolichotkeys AppleSymbolicHotKeys 27 enabled)" = "True" ] || die "関係のないショートカットを変えた"
[ -d "$md/home/Pictures/Screenshots" ] || die "スクリーンショットの保存先を作っていない"
grep -qx "Dock" "$md/killall.log" || die "Dock を起動し直していない"
grep -q "ログインし直す" "$md/apply.log" || die "ログインし直しが要ることを伝えていない"
macos_defaults --check > /dev/null 2>&1 || die "入れた直後の --check が 0 で終わらない"

# 2 回目は何も書かず、何も起動し直さない
rm "$md/db/.writes" "$md/killall.log"
macos_defaults > "$md/again.log" 2>&1 || die "2 回目の実行が失敗した"
[ ! -e "$md/db/.writes" ] || { cat "$md/db/.writes"; die "2 回目の実行で設定を書いた"; }
[ ! -e "$md/killall.log" ] || die "2 回目の実行でアプリを起動し直した"

# 1 つだけ違うときは、それだけを直し、関係するアプリだけを起動し直す
fake_set com.apple.dock orientation -string bottom
macos_defaults > /dev/null 2>&1 || die "直す実行が失敗した"
[ "$(cat "$md/db/.writes")" = "com.apple.dock orientation" ] || die "違っていない設定まで書いた"
[ "$(cat "$md/killall.log")" = "Dock" ] || die "関係のないアプリを起動し直した"

# 標準入力からでも流せる（リポジトリを持たないユーザーに SSH 越しで入れる）
fake_set com.apple.dock orientation -string bottom
HOME="$md/home" PATH="$md/bin:$SAFE_PATH" FAKE_DEFAULTS_DB="$md/db" /bin/bash -s < macos/defaults.sh > /dev/null 2>&1 || die "標準入力からの実行が失敗した"
[ "$(fake_value com.apple.dock orientation)" = "left" ] || die "標準入力からの実行で設定が入らない"
HOME="$md/home" PATH="$md/bin:$SAFE_PATH" FAKE_DEFAULTS_DB="$md/db" /bin/bash -s -- --help < macos/defaults.sh | grep -q -- "--check" || die "標準入力からの --help が壊れている"
if macos_defaults --nope > /dev/null 2>&1; then die "知らない引数で 0 で終わった"; fi
echo "ok"

echo "== cmux のフックの取り込み =="
# cmux ssh の先で状態と通知を出すフックは、設定がリンクだと cmux が自分では入れない。cmux/sync-hooks.py が取り込む
ch="$TMP/cmux-hooks"
mkdir -p "$ch/repo/claude" "$ch/repo/codex" "$ch/bin"
cat > "$ch/bin/cmux-tui" <<'STUB'
#!/usr/bin/env python3
# 偽物: 本物と同じく、HOME の下の設定にフックを書く。FAKE_EVENTS で書くイベントを変える
import json, os, sys
assert sys.argv[1:] == ["agent", "hook", "install", "claude", "codex"], sys.argv
home = os.environ["HOME"]
def entry(agent, event):
    return {"hooks": [{"command": "\"${CMUX_TUI_HOOK:-:}\" '%s' '%s';#cmux-tui-journal-hook" % (agent, event), "timeout": 5, "type": "command"}]}
events = os.environ.get("FAKE_EVENTS", "Stop,Setup").split(",")
for agent, path in (("claude", ".claude/settings.json"), ("codex", ".codex/hooks.json")):
    os.makedirs(os.path.dirname(os.path.join(home, path)), exist_ok=True)
    with open(os.path.join(home, path), "w") as f:
        json.dump({"hooks": {e: [entry(agent, e)] for e in events}}, f)
STUB
chmod +x "$ch/bin/cmux-tui"
cat > "$ch/repo/claude/settings.json" <<'JSON'
{
  "model": "x",
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "mine"
          }
        ]
      }
    ]
  }
}
JSON
printf '{\n  "hooks": {}\n}\n' > "$ch/repo/codex/hooks.json"
sync_hooks() { HOME="$ch/home" PATH="$SAFE_PATH" python3 cmux/sync-hooks.py --repo "$ch/repo" --cmux-tui "$ch/bin/cmux-tui" "$@"; }
hook_commands() { python3 -c 'import json,sys; h=json.load(open(sys.argv[1]))["hooks"]; print(" ".join("%s:%s" % (e, "|".join(x["command"].split(";")[0] for g in h[e] for x in g["hooks"])) for e in sorted(h)))' "$1"; }
mkdir -p "$ch/home"
if sync_hooks --check > /dev/null 2>&1; then die "取り込んでいないのに --check が 0 で終わった"; fi
cp "$ch/repo/claude/settings.json" "$ch/before.json"
sync_hooks --check > /dev/null 2>&1 || true
cmp -s "$ch/repo/claude/settings.json" "$ch/before.json" || die "--check が設定を書き換えた"
sync_hooks > /dev/null || die "取り込みが失敗した"
[ "$(hook_commands "$ch/repo/claude/settings.json")" = "Setup:\"\${CMUX_TUI_HOOK:-:}\" 'claude' 'Setup' Stop:mine|\"\${CMUX_TUI_HOOK:-:}\" 'claude' 'Stop'" ] || die "Claude Code のフックが期待と違う: $(hook_commands "$ch/repo/claude/settings.json")"
[ "$(hook_commands "$ch/repo/codex/hooks.json")" = "Setup:\"\${CMUX_TUI_HOOK:-:}\" 'codex' 'Setup' Stop:\"\${CMUX_TUI_HOOK:-:}\" 'codex' 'Stop'" ] || die "Codex のフックが期待と違う"
grep -q '"model": "x"' "$ch/repo/claude/settings.json" || die "フック以外の設定が消えた"
sync_hooks --check > /dev/null || die "取り込んだ直後に --check が差分を報告した"
cp "$ch/repo/claude/settings.json" "$ch/after.json"
sync_hooks > /dev/null
cmp -s "$ch/repo/claude/settings.json" "$ch/after.json" || die "2 回目の取り込みで設定が変わった"
# cmux の更新でイベントが減ったら、古いフックは消える。自分のフックは残る
FAKE_EVENTS=Setup sync_hooks > /dev/null
[ "$(hook_commands "$ch/repo/claude/settings.json")" = "Setup:\"\${CMUX_TUI_HOOK:-:}\" 'claude' 'Setup' Stop:mine" ] || die "古い cmux のフックが残ったか、自分のフックが消えた: $(hook_commands "$ch/repo/claude/settings.json")"
[ "$(hook_commands "$ch/repo/codex/hooks.json")" = "Setup:\"\${CMUX_TUI_HOOK:-:}\" 'codex' 'Setup'" ] || die "空になったイベントが残った"
[ ! -e "$ch/home/.claude" ] && [ ! -e "$ch/home/.codex" ] && [ ! -e "$ch/home/.local" ] || die "取り込みが HOME の設定に触った"
if HOME="$ch/home" PATH="$SAFE_PATH" python3 cmux/sync-hooks.py --repo "$ch/repo" --cmux-tui "$ch/nope" > /dev/null 2>&1; then die "cmux-tui が無いのに 0 で終わった"; fi
echo "ok"

echo "すべて通った"
