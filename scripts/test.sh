#!/bin/bash
# 手元の環境を変更せずに dotfiles をテストする。一時ディレクトリを HOME にして install.sh を実行する。
#   ./scripts/test.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 本物の brew、code、git を呼び出さないよう、PATH を最小限にする。必要なスタブは STUB に配置する
SAFE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
unset CMUX_TUI_HOOK XDG_DATA_HOME
STUB="$TMP/stub"
mkdir -p "$STUB"

die() { echo "FAIL: $*" >&2; exit 1; }

# macOS 標準の bash 3.2 で実行する
install() { # HOME [引数...]
    local home="$1"; shift
    HOME="$home" PATH="$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew "$@" 2> "$TMP/stderr.log" || { cat "$TMP/stderr.log" >&2; return 1; }
    [ ! -s "$TMP/stderr.log" ] || { cat "$TMP/stderr.log" >&2; die "install.sh が標準エラーに出力した"; }
}

# HOME の内容（種類、リンク先、ファイルのチェックサム）を 1 行ずつ出力する。前後の比較に使う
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
    [ "$(readlink "$1")" = "$2" ] || die "リンク先が期待と異なる: $1 -> $(readlink "$1")（期待 $2）"
    [ -e "$1" ] || die "リンク先が存在しない: $1"
}

# node が無いときにスキップすると、フックとサイドバーをテストしていないのに成功したように見える
command -v node >/dev/null 2>&1 || die "node が見つからないため、フックとサイドバーをテストできません。node をインストールしてから再実行してください"

echo "== 構文 =="
/bin/bash -n install.sh
/bin/bash -n scripts/test.sh
/bin/bash -n macos/defaults.sh
for f in .zshrc scripts/*.zsh; do
    zsh -n "$f"
done

echo "== エージェントの設定 =="
plutil -convert json -o /dev/null claude/settings.json || die "claude/settings.json が JSON として解析できない"
plutil -convert json -o /dev/null codex/hooks.json || die "codex/hooks.json が JSON として解析できない"
plutil -convert json -o /dev/null cmux/dock.json || die "cmux/dock.json が JSON として解析できない"
/usr/bin/python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' cmux/sidebar-feed.py || die "cmux/sidebar-feed.py が Python として解析できない"
# 公開されるので、マシン固有のパスを含めない
if grep -n "/Users/" claude/settings.json codex/hooks.json agents/AGENTS.md; then die "ハードコードしたパスが含まれている"; fi

echo "== rm を書き直させるフック =="
node scripts/test-rm-rewrite.mjs

echo "== 危険なコマンドを書き直させるフック =="
node scripts/test-command-guard.mjs
python3 -c 'import json,sys; ok=lambda f: "command-guard.mjs" in open(f).read(); sys.exit(not (ok("claude/settings.json") and ok("codex/hooks.json")))' || die "危険なコマンドのフックが登録されていない"

echo "== Chrome のプロファイルを確認させるフック =="
node scripts/test-chrome-profile.mjs
python3 -c 'import json,sys; m=[g.get("matcher") for g in json.load(open("claude/settings.json"))["hooks"]["PreToolUse"]]; sys.exit("mcp__claude-in-chrome__.*" not in m)' || die "Chrome のプロファイルを確認させるフックが settings.json に登録されていない"

echo "== cmux に渡す手番の終了 =="
node scripts/test-cmux-stop.mjs

echo "== cmux-tui のフィルターの再配置 =="
home="$TMP/hook home"
hook="$home/.local/share/cmux-tui/bin/cmux-tui-hook"
mkdir -p "$home"
install "$home" --headless > /dev/null
[ ! -e "$hook" ] && [ ! -e "$hook.real" ] || die "cmux-tui が無いのにフックを作成した"
mkdir -p "$(dirname "$hook")"
printf '#!/bin/sh\necho v1\n' > "$hook"
chmod +x "$hook"
for version in v1 v2; do
    cp "$hook" "$TMP/$version"
    if HOME="$home" PATH="$SAFE_PATH" /bin/bash install.sh --headless --check > "$TMP/check.log" 2>&1; then
        die "--check がフィルターの上書きを検出しなかった"
    fi
    grep -Fq "$hook" "$TMP/check.log" || die "--check がフックの場所を報告しなかった"
    install "$home" --headless --dry-run > /dev/null
    cmp -s "$hook" "$TMP/$version" || die "--check または --dry-run がフックを書き換えた"
    install "$home" --headless > /dev/null
    [ ! -L "$hook" ] && cmp -s "$hook" cmux/cmux-tui-hook || die "フィルターが実ファイルとして配置されていない"
    [ -x "$hook.real" ] && cmp -s "$hook.real" "$TMP/$version" || die "元のフックを保存できていない"
    [ "$("$hook" claude SessionStart)" = "$version" ] || die "フィルターが古いフックを呼び出した"
    install "$home" --headless --check > /dev/null
    snapshot "$home" > "$TMP/before.txt"
    install "$home" --headless > /dev/null
    snapshot "$home" > "$TMP/after.txt"
    cmp -s "$TMP/before.txt" "$TMP/after.txt" || die "再実行でフィルターか退避先が変わった"
    if [ "$version" = v1 ]; then
        printf '#!/bin/sh\necho v2\n' > "$hook"
    fi
done
grep -rq "echo v1" "$home/.dotfiles-backup" || die "以前の .real を退避しなかった"
echo "# old" >> "$hook"
install "$home" --headless > /dev/null
cmp -s "$hook" cmux/cmux-tui-hook && cmp -s "$hook.real" "$TMP/v2" || die "古いフィルターを元のフックと取り違えた"
mv "$hook.real" "$TMP/saved"
for flag in --check --no-brew; do
    if HOME="$home" PATH="$SAFE_PATH" /bin/bash install.sh --headless "$flag" > "$TMP/check.log" 2>&1; then
        die ".real の欠落を検出しなかった"
    fi
    [ ! -e "$hook.real" ] || die "フィルター自身を .real として保存した"
done

echo "== 自作のスキル =="
/usr/bin/python3 scripts/test-local-cleanup.py 2> "$TMP/cleanup.log" || { cat "$TMP/cleanup.log" >&2; die "掃除のスキルのテストが失敗した"; }
/usr/bin/python3 scripts/test-pcloud.py 2> "$TMP/pcloud.log" || { cat "$TMP/pcloud.log" >&2; die "pCloud のスキルのテストが失敗した"; }
# 公開されるので、マシン固有のパスを含めない
if grep -rn "/Users/" agents/skills; then die "ハードコードしたパスが含まれている"; fi

echo "== ドックの端末 =="
/bin/sh -n cmux/dock-control
# スタブの cmux に渡された引数を記録し、再開コマンドの登録と、開くコマンドの選び方を確認する
DOCK="$TMP/dock"
mkdir -p "$DOCK/bin" "$DOCK/home/.local/bin"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/cmux.log"\n' "$DOCK" > "$DOCK/bin/cmux"
printf '#!/bin/sh\necho board\n' > "$DOCK/home/.local/bin/agent-x"
printf '#!/bin/sh\necho fallback "$@"\n' > "$DOCK/bin/other"
chmod +x "$DOCK/bin/cmux" "$DOCK/home/.local/bin/agent-x" "$DOCK/bin/other"
dock() { HOME="$DOCK/home" PATH="$DOCK/bin:$SAFE_PATH" SHELL=/usr/bin/true "$ROOT/cmux/dock-control" "$@"; }
[ "$(dock agent-x other arg)" = "board" ] || die "dock-control が、インストールされているコマンドを開かない"
[ "$(tail -1 "$DOCK/cmux.log")" = "'$ROOT/cmux/dock-control' agent-x other arg" ] || die "dock-control が、自分自身を再開コマンドとして登録しない: $(cat "$DOCK/cmux.log")"
[ "$(dock agent-none other arg)" = "fallback arg" ] || die "dock-control が、代替のコマンドを開かない"
dock agent-none || die "dock-control が、代替のコマンドが無いときにシェルを開かない"
printf '#!/bin/sh\necho shell\n' > "$DOCK/bin/shell"
chmod +x "$DOCK/bin/shell"
[ "$(HOME="$DOCK/home" PATH="$DOCK/bin:$SAFE_PATH" SHELL="$DOCK/bin/shell" "$ROOT/cmux/dock-control" agent-none missing arg)" = shell ] ||
    die "代替コマンドも未インストールのときにシェルを開かない"
# 再開しても引数の境界とクォートを保つ
printf '#!/bin/sh\nprintf "<%%s>\\n" "$@"\n' > "$DOCK/bin/args"
chmod +x "$DOCK/bin/args"
expected=$(dock agent-none args "a b" "" "it's" 'a$b' "x'y")
resume=$(tail -1 "$DOCK/cmux.log")
[ "$(HOME="$DOCK/home" PATH="$DOCK/bin:$SAFE_PATH" /bin/sh -c "$resume")" = "$expected" ] ||
    die "再開コマンドの引数が変わった"
# cmux が無いマシンでも開ける
[ "$(HOME="$DOCK/home" PATH="$SAFE_PATH" "$ROOT/cmux/dock-control" agent-x)" = "board" ] || die "dock-control が、cmux の無いマシンでコマンドを開けない"
# ドックとサイドバーは、PATH にも agent-board があれば ~/.local/bin を優先する
printf '#!/bin/sh\nexit 1\n' > "$DOCK/bin/agent-board"
printf '#!/bin/sh\necho "[]"\n' > "$DOCK/home/.local/bin/agent-board"
chmod +x "$DOCK/bin/agent-board" "$DOCK/home/.local/bin/agent-board"
dock agent-board >/dev/null || die "ドックが ~/.local/bin の agent-board を優先しない"
HOME="$DOCK/home" PATH="$DOCK/bin:$SAFE_PATH" /usr/bin/python3 - <<'PY'
import runpy
assert runpy.run_path("cmux/sidebar-feed.py")["agent_states"]() == [], "サイドバーが ~/.local/bin の agent-board を優先しない"
PY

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
assert counts() == {"rev": 0, "pr": 2, "failed": 1, "iss": 4}, "Issue の和集合か PR の内訳が期待と異なる"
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
# 端末のプロセスと、端末から切り離された子孫を合計する。親が launchd のプロセスと、表に無い端末は含めない
assert load({"ttys001": "a", "ttys009": "b"}, table) == {"a": [56, 4]}, "子孫の合計が期待と異なる"
assert load({}, table) == {}, "端末が分からないのに値を返した"
PY

echo "== サイドバーに表示しない、エージェント自身のポート =="
/usr/bin/python3 - <<'PY'
import runpy

ports = runpy.run_path("cmux/sidebar-feed.py")["agent_ports"]
listing = "p10\nf19\nn127.0.0.1:51782\np20\nf5\nn*:3210\nf6\nn[::1]:3210\np30\nf7\nn127.0.0.1:63680\nf8\nn127.0.0.1:63680\n"
commands = {10: "/home/someone/.local/bin/claude", 20: "node", 30: "claude"}
# エージェントがリッスンしているポートだけを、重複なく返す
assert ports(listing, commands.get) == [51782, 63680], ports(listing, commands.get)
assert ports("p20\nn*:3210\n", commands.get) == [], "エージェントが無いときに空のリストを返さない"
PY

echo "== サイドバーの Docker の使用状況 =="
cat > "$STUB/docker" <<'DOCKER'
#!/bin/sh
[ "$DOCKER_MODE" = down ] && exit 1
case "$1" in
    ps)
        [ "$DOCKER_MODE" = empty ] && exit 0
        [ "$DOCKER_MODE" = limited ] && { printf 'aaa\tapp-db-1\tapp\nbbb\tapp-web-1\tapp\n'; exit 0; }
        printf 'aaa\tapp-db-1\tapp\nbbb\tapp-web-1\tapp\nccc\tlonely\t\n' ;;
    info)
        [ "$2" = --format ] && [ "$3" = '{{.MemTotal}}' ] || exit 1
        [ "$DOCKER_MODE" = noinfo ] && exit 1
        [ "$DOCKER_MODE" = invalid ] && { echo -1; exit 0; }
        echo 8589934592 ;;
    system)
        [ "$DOCKER_MODE" = nodisk ] && exit 1
        printf '25.4GB\t18.42GB (72%%)\n31.38MB\t49.15kB (0%%)\n4.412GB\t1.43GB (32%%)\n7.577GB\t5.173GB\n' ;;
    stats)
        [ "$DOCKER_MODE" = limited ] && { printf 'aaa\t1.50%%\t768MiB / 1GiB\nbbb\t0.25%%\t768MiB / 1GiB\n'; exit 0; }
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
# ディスクは、イメージ、コンテナ、ボリューム、ビルドキャッシュの合計と、そのうち削除できる量
assert feed["docker_disk"]() == [35687, 23864]
# プロジェクトごとにまとめ、メモリの多い順に並べる。compose でないコンテナは名前で表示する。一覧に無いコンテナは数えない
assert usage() == {"n": 3, "cpu": 12, "mem": 2148, "cap": 8192,
                   "top": [["app", 2, 2048], ["lonely", 1, 100]], "more": 0}, usage()
# どのコンテナにも 1 GiB の制限があっても、VM のメモリは 8 GiB
os.environ["DOCKER_MODE"] = "limited"
found = usage(patience=feed["PROBE_PATIENCE"])
assert found["mem"] == 1536 and found["cap"] == 8192, found
# VM の総メモリを取得できなくても、使用量は返す
for mode in ("noinfo", "invalid"):
    os.environ["DOCKER_MODE"] = mode
    found = usage()
    assert found["mem"] == 2148 and found.get("cap") is None, found
os.environ["DOCKER_MODE"] = "empty"
assert usage() == {"n": 0}, "コンテナが無いときの値が期待と異なる"
# ディスクの使用量だけ取得できなくても、ほかの値は返す
os.environ["DOCKER_MODE"] = "nodisk"
assert feed["docker_disk"]() is None and usage()["n"] == 3, "ディスクの使用量を取得できないときの値が期待と異なる"
os.environ["DOCKER_MODE"] = "down"
assert usage() is None, "Docker が停止しているのに値を返した"
PY
rm "$STUB/docker"

echo "== サイドバーの CPU 使用率と通信量の欠測 =="
/usr/bin/python3 - <<'PY'
import json
import runpy
from unittest.mock import patch

main = runpy.run_path("cmux/sidebar-feed.py")["main"]
feed = main.__globals__
notes = []
received = iter(["100", "200", "-", "400", "500"])

def sh(*cmd, **kwargs):
    if cmd[0] == "sysctl":
        return "2"
    if cmd[0] == "ps":
        return "10.0\n20.0\n" if notes else "10.0\n-\n"
    if cmd[0] == "route":
        return "interface: en0"
    if cmd[0] == "netstat":
        return f"en0 1500 <Link#14> 111 0 {next(received)} 333 0 500 0"
    if cmd[0] == feed["CMUX"] and cmd[1] == "workspace-action":
        notes.append(json.loads(cmd[-1].removeprefix("@sys ")))
        return "ok"
    return ""

ticks = iter([True, True, True, True, False])
with patch.dict(feed, sh=sh, cmux_pid=lambda: 1, take_lock=lambda host: True, alive=lambda host: next(ticks),
                carrier=lambda: (True, "anchor", []), agent_states=lambda: None), \
     patch("threading.Thread.start"), patch("time.sleep") as sleep, patch("time.monotonic", lambda: 5 * sleep.call_count):
    main()
# 取得できなかった項目だけを欠測にする。通信量は、累計を 2 回続けて取得できたら復帰する
assert [note["cpu"] for note in notes] == [None, {"pct": 15}, {"pct": 15}, {"pct": 15}], notes
assert [note["net"] for note in notes] == [{"down": 160, "up": 0}, None, None, {"down": 160, "up": 0}], notes
PY

echo "== サイドバーの通信量 =="
cat > "$STUB/route" <<'ROUTE'
#!/bin/sh
echo "  interface: $FAKE_INTERFACE"
ROUTE
cat > "$STUB/netstat" <<'NETSTAT'
#!/bin/sh
echo "Name       Mtu   Network       Address            Ipkts Ierrs     Ibytes    Opkts Oerrs     Obytes  Coll"
case "$3" in
    en0) echo "en0        1500  <Link#14>   aa:bb:cc:dd:ee:ff 111 0 222222 333 0 444444 0" ;;
    utun5) echo "utun5      1280  <Link#25>                     111 0 222222 333 0 444444 0" ;;
    en1) echo "en1        1500  <Link#15>   aa:bb:cc:dd:ee:ff 111 0 - 333 0 444444 0" ;;
    en2) echo "en2        1500  <Link#16>   aa:bb:cc:dd:ee:ff 111 0 222222 333 0 - 0" ;;
esac
NETSTAT
chmod +x "$STUB/route" "$STUB/netstat"
PATH="$STUB:$SAFE_PATH" /usr/bin/python3 - <<'PY'
import os
import runpy

counters = runpy.run_path("cmux/sidebar-feed.py")["counters"]
os.environ["FAKE_INTERFACE"] = "en0"
assert counters() == ("en0", 222222, 444444), counters()
# VPN のインターフェースの行には Address の列が無い
os.environ["FAKE_INTERFACE"] = "utun5"
assert counters() == ("utun5", 222222, 444444), counters()
for interface in ("en1", "en2"):
    os.environ["FAKE_INTERFACE"] = interface
    assert counters() is None, "送受信の一方のバイト数が分からないのに値を返した"
PY
rm "$STUB/route" "$STUB/netstat"

echo "== サイドバーのアンカーの説明文 =="
/usr/bin/python3 - <<'PY'
import json
import runpy
from unittest.mock import patch

main = runpy.run_path("cmux/sidebar-feed.py")["main"]
feed = main.__globals__
anchor = {"ref": "anchor", "description": ""}
writes = []

def sh(*cmd, **kwargs):
    if cmd[0] == "sysctl":
        return "1"
    if cmd[0] != feed["CMUX"]:
        return ""
    if cmd[1] == "workspace-group":
        return json.dumps({"groups": [{"anchor_workspace_ref": "anchor"}]})
    if cmd[1] == "workspace":
        return json.dumps({"workspaces": [anchor]})
    if cmd[1] == "workspace-action":
        writes.append(cmd[-1])
        anchor["description"] = cmd[-1]
        return "ok"
    return ""

def agents():
    # 2 回目の収集中に、人がアンカーの説明文を書き換えた
    if writes:
        anchor["description"] = "作業メモ"

ticks = iter([True, True, False])
with patch.dict(feed, sh=sh, cmux_pid=lambda: 1, take_lock=lambda host: True, alive=lambda host: next(ticks), agent_states=agents), \
     patch("threading.Thread.start"), patch("time.sleep") as sleep, patch("time.time", lambda: 100 + 5 * sleep.call_count):
    main()
assert len(writes) == 1 and writes[0].startswith("@sys "), writes
assert anchor["description"] == "作業メモ", "人が書いた説明文を上書きした"
PY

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
                    carrier=lambda: (True, "anchor", []), alive=lambda host: not notes, counters=lambda: None,
                    battery=lambda: None, cpu=lambda cores: None, memory=lambda total: None,
                    tty_workspaces=lambda: {"ttys001": "w"}, workspace_load=lambda owners: {"w": [3, 20]},
                    agent_ports=lambda: [51782]), \
         patch.object(feed["Feed"], "latest", lambda source: source.collect() if source.collect is feed["agent_ports"] else None), \
         patch("threading.Thread.start"), patch("time.sleep"):
        main()
    return notes.pop()

assert collect("ok").get("agents") == [
    {"phase":"busy", "workspaceId":"w", "surfaceId":"s", "sinceEpoch":10, "lastActivityAt":12}
], "agent-board の結果が説明文に含まれない"
assert collect("ok").get("load") == {"w": [3, 20]}, "ワークスペースごとの負荷が説明文に含まれない"
assert collect("ok").get("name") == "my-mac", "このマシンの名前が説明文に含まれない"
assert collect("ok").get("agentPorts") == [51782], "エージェント自身のポートが説明文に含まれない"
stub = Path(os.environ["PATH"].split(":")[0]) / "agent-board"
local = Path.home() / ".local/bin/agent-board"
local.parent.mkdir(parents=True)
stub.rename(local)
assert collect("empty").get("agents") == [], "空の一覧が説明文に含まれない"
for result in ("fail", "broken", "timeout"):
    assert "agents" not in collect(result), result
local.unlink()
assert "agents" not in collect("absent"), "agent-board が未インストールなのに一覧が説明文に含まれている"
PY

echo "== 実行中のセッションの記録 =="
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
assert sorted(one["id"] for one in saved) == ["aaaa-1", "bbbb-2"], f"実行中の対話セッション以外が記録されたか、記録が漏れた: {saved}"
assert lost() == [], "再起動していないのに、失われたセッションがある"

# 終了しようとしているセッションは、記録から外す
# マシンの停止時にも SessionEnd は発生する（本人が終了したのではない）。そのセッションは、復元の対象に残す
record({"hook_event_name": "SessionEnd", "session_id": "bbbb-2", "reason": "other"})
saved = json.loads((home / ".local/state/agent-sessions/100.json").read_text())
assert sorted(one["id"] for one in saved) == ["aaaa-1", "bbbb-2"], f"マシンの停止で終了したセッションを記録から外した: {saved}"
# マシンの停止時は、セッションが順に終了する。先に終了したセッションを、あとから終了するセッションの記録で消さない
session(999999998, "aaaa-1", "/work/app", name="直す\t件")
(live / f"{me}.json").unlink()
record({"hook_event_name": "SessionEnd", "session_id": "bbbb-2", "reason": "other"})
saved = json.loads((home / ".local/state/agent-sessions/100.json").read_text())
assert sorted(one["id"] for one in saved) == ["aaaa-1", "bbbb-2"], f"マシンの停止で先に終了したセッションが記録から漏れた: {saved}"
(live / "999999998.json").unlink()
session(me, "aaaa-1", "/work/app", name="直す\t件")
record({"hook_event_name": "SessionEnd", "session_id": "bbbb-2", "reason": "prompt_input_exit"})
saved = json.loads((home / ".local/state/agent-sessions/100.json").read_text())
assert [one["id"] for one in saved] == ["aaaa-1"], saved
record({"hook_event_name": "Stop", "session_id": "bbbb-2"})

# 再起動した状態。プロセスは消え、Claude Code が書いたファイルにも依存しない
for path in live.glob("*.json"):
    path.unlink()
boot.write_text("200")
assert sorted(lost()) == [["/work/app", "aaaa-1", "直す 件"], ["/work/lib", "bbbb-2", ""]], f"前回の起動中に実行されていたセッションの一覧が期待と異なる: {lost()}"
# 再起動のあとの最初のフックで、前回の記録を失わない
(live / "9.json").write_text(json.dumps({"pid": me, "sessionId": "eeee-9", "cwd": "/work/new", "kind": "interactive"}))
record()
assert sorted(one[1] for one in lost()) == ["aaaa-1", "bbbb-2"], "再起動のあとのフックで、前回の記録が消えた"
# 復元したセッションは、一覧に含めない
(live / "10.json").write_text(json.dumps({"pid": me, "sessionId": "aaaa-1", "cwd": "/work/app", "kind": "interactive"}))
assert [one[1] for one in lost()] == ["bbbb-2"], "復元したセッションが、再び一覧に含まれた"
# 古い起動の記録は、件数を限って残す
for old in range(1, 9):
    (home / f".local/state/agent-sessions/{old}.json").write_text("[]")
record()
kept = sorted(int(p.stem) for p in (home / ".local/state/agent-sessions").glob("*.json"))
assert kept == [6, 7, 8, 100, 200], kept
print("ok")
PY

echo "== SSH の接続先に残った端末の掃除 =="
/usr/bin/python3 - <<'PY'
import importlib.machinery, importlib.util
loader = importlib.machinery.SourceFileLoader("tidy", "remote/tidy")
tidy = importlib.util.module_from_spec(importlib.util.spec_from_loader("tidy", loader))
loader.exec_module(tidy)

assert tidy.seconds("05") == 5 and tidy.seconds("02:05") == 125 and tidy.seconds("1-01:00:00") == 90000, "ps の経過時間の変換結果が期待と異なる"

OLD = 3600
terminals = [
    {"id": "t-exited", "lifecycle": "exited", "title": "done"},
    {"id": "t-shown", "lifecycle": "running"},      # 画面に表示されている、入力を待っているだけのシェル
    {"id": "t-agent", "lifecycle": "running", "title": "busy"},  # 画面に表示されていないが、エージェントが実行中
    {"id": "t-orphan", "lifecycle": "running"},     # 画面に表示されておらず、シェルが入力を待っているだけ
    {"id": "t-young", "lifecycle": "running"},      # 開いたばかり
    {"id": "t-unknown", "lifecycle": "running"},    # プロセスを取得できない
]
pids = {"t-shown": 10, "t-agent": 20, "t-orphan": 30, "t-young": 40, "t-unknown": -1}
table = {
    # PID: (親の PID, 起動してからの秒数, プロセスグループ, フォアグラウンドのプロセスグループ, コマンドライン)
    10: (1, OLD, 10, 10, "-zsh"),
    20: (1, OLD, 20, 22, "sh -c zsh -li"), 21: (20, OLD, 21, 22, "zsh -li"), 22: (21, OLD, 22, 22, "claude"),
    30: (1, OLD, 30, 31, "sh -c zsh -li"), 31: (30, OLD, 31, 31, "zsh -li"),
    40: (1, 5, 40, 40, "-zsh"),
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

# 組み込みコマンドを実行中のスクリプトは、子孫がシェルだけでも、入力を待っているシェルではない
def idle(*rows):
    return tidy.idle_shell(rows[0][0], {pid: (parent, OLD, group, front, line) for pid, parent, group, front, line in rows})
assert idle((1, 0, 1, 1, "-/bin/zsh"))
assert not idle((1, 0, 1, 2, "-zsh"), (2, 1, 2, 2, "bash deploy.sh")), "フォアグラウンドのスクリプトを実行中の端末を閉じうる"
assert not idle((1, 0, 1, 2, "-zsh"), (2, 1, 2, 2, "bash")), "標準入力から読み込んだスクリプトを実行中の端末を閉じうる"
assert not idle((1, 0, 1, 1, "-zsh"), (2, 1, 2, 1, "bash job.sh")), "バックグラウンドのスクリプトを実行中の端末を閉じうる"
assert not idle((1, 0, 1, 1, "/bin/zsh ./deploy.sh")), "シェルの代わりに起動したスクリプトを閉じうる"
assert not idle((1, 0, 1, 1, "sh -c read x")), "シェルの代わりに起動したコマンドを閉じうる"
assert not idle((1, 0, 1, 1, "sh -c bash deploy.sh"), (2, 1, 1, 1, "bash deploy.sh"))

# 本物の ps と擬似端末で確認する
import os, pty, select, signal, tempfile, time
tidy.YOUNG_SECONDS = 0
def wait_for(expected):
    for _ in range(50):
        # 端末の出力を読み捨てる（溜まったままにすると、擬似端末の中のシェルが停止する）
        while select.select([terminal], [], [], 0)[0]:
            os.read(terminal, 1024)
        if tidy.idle_shell(shell, tidy.processes()) == expected:
            return True
        time.sleep(0.1)
    return False
with tempfile.NamedTemporaryFile("w", suffix=".sh") as script:
    script.write("read line\n")
    script.flush()
    shell, terminal = pty.fork()
    if shell == 0:
        os.execve("/bin/zsh", ["-zsh", "-f", "-i"], {"PS1": "READY", "TERM": "dumb"})
    try:
        # プロンプトが表示される前に入力すると、zsh が入力を破棄する
        shown = b""
        while b"READY" not in shown:
            shown += os.read(terminal, 1024)
        assert wait_for(True), "入力を待っている本物のシェルを、実行中と判定した"
        os.write(terminal, b"/bin/bash %s\n" % script.name.encode())
        assert wait_for(False), "スクリプトを実行中の本物の端末を、入力待ちと判定した"
        os.write(terminal, b"done\n")
        assert wait_for(True), "スクリプトが終了したのに、実行中と判定した"
    finally:
        os.kill(shell, signal.SIGKILL)
        os.close(terminal)
        os.waitpid(shell, 0)
PY
# 実際の処理の流れ: cmux と ps をスタブにして、選ばれた対象にだけ閉じる命令が送られることを確認する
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
printf '#!/bin/sh\nprintf "%%s\\n" "20 1 01:00:00 20 21 -zsh" "21 20 01:00:00 21 21 /x/claude" "30 1 01:00:00 30 30 -zsh"\n' > "$TMP/tidy-bin/ps"
chmod +x "$tidy_home/.local/bin/cmux-tui" "$TMP/tidy-bin/ps"
HOME="$tidy_home" PATH="$TMP/tidy-bin:$SAFE_PATH" remote/tidy -n > "$TMP/tidy.out"
[ ! -e "$tidy_home/closed" ] || die "-n を付けたのに端末かワークスペースを閉じた"
[ "$(cut -f4 "$TMP/tidy.out" | tr '\n' ' ')" = "t1 t3 w2 " ] || die "閉じる対象が期待と異なる: $(cat "$TMP/tidy.out")"
HOME="$tidy_home" PATH="$TMP/tidy-bin:$SAFE_PATH" remote/tidy > /dev/null
[ "$(tr '\n' ',' < "$tidy_home/closed")" = "terminal t1 close,terminal t3 close,workspace w2 close," ] || die "閉じた対象が期待と異なる: $(cat "$tidy_home/closed")"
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
# navigate の 1 回目は、再試行を求めて失敗する（cmux 0.65.2 の動作）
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
assert get(url, "bytes=1-3") == (206, b"bcd", "bytes 1-3/6"), f"範囲リクエストへの応答が期待と異なる: {get(url, 'bytes=1-3')}"
assert get(url, "bytes=4-") == (206, b"ef", "bytes 4-5/6")
assert get(url, "bytes=-2") == (206, b"ef", "bytes 4-5/6")
assert get(url, "bytes=9-")[0] == 416
assert get(url.replace("secret", "guess"))[0] == 404, "トークンが違うのにファイルを返した"
assert get(f"http://localhost:{port}/my%20file.txt")[0] == 404, "トークンが無いのにファイルを返した"
assert get(show["url_for"](port, "secret"))[0] == 200, "ディレクトリの一覧を返さない"
server.shutdown()

# アクセスが無ければ終了する
server, port = show["serve"](folder, "secret", idle=0.2)
threading.Thread(target=server.serve_forever, daemon=True).start()
import time
time.sleep(1.5)
try:
    urllib.request.urlopen(show["url_for"](port, "secret"), timeout=1)
    raise SystemExit("アクセスの無いサーバーが終了していない")
except OSError:
    pass

# 手元のマシンでは open に渡す
env = {k: v for k, v in os.environ.items() if k != "SSH_CONNECTION"}
target = os.path.join(folder, "my file.txt")
assert subprocess.run(["remote/show", target], env=env).returncode == 0
assert log.read_text().strip() == target, "手元のマシンで open に渡していない"
assert subprocess.run(["remote/show", "/nonexistent/x"], env=env, capture_output=True).returncode == 1

# 別のマシンでは、ファイルを HTTP で配信し、開いてほしい URL を書き込む
log.unlink()
far = dict(env, SSH_CONNECTION="1 2 3 4")
done = subprocess.run([os.path.abspath("remote/show"), target], env=far, capture_output=True, text=True, cwd=folder)
assert done.returncode == 0, done.stderr
assert not log.exists(), "別のマシンで open を呼び出した"
requests = Path(os.environ["HOME"]) / show["REQUESTS"]
request = json.loads(requests.read_text().strip())
assert request["cwd"] == os.path.realpath(folder), request
assert abs(time.time() - request["at"]) < 60, request
assert request["url"].startswith("http://localhost:") and request["url"].endswith("/my%20file.txt"), request
assert get(request["url"], "bytes=1-3")[1] == b"bcd", "書き込んだ URL からファイルを取得できない"
Path(folder, "secret.env").write_text("KEY=1")
base = request["url"].rsplit("/", 1)[0]
assert get(base + "/secret.env")[0] == 404, "指定したファイルと同じディレクトリの別のファイルを返した"
assert get(base + "/")[0] == 404, "ファイルを指定しただけなのに、ディレクトリの一覧を返した"

assert (requests.stat().st_mode & 0o777, requests.parent.stat().st_mode & 0o777) == (0o600, 0o700), "トークンを含むファイルを、ほかのユーザーが読める"

# cmux を再起動すると、前の cmux が起動した常駐プロセスは操作を受け付けてもらえなくなる。所有者の cmux が終了したら、
# 接続を切って終了する（接続先に接続していないあいだも監視する）
from unittest.mock import patch
class Stream:
    ended = False
    def terminate(self):
        self.ended = True
left, stream, lives = [], Stream(), iter([True, True, False])
with patch.dict(show["watch_owner"].__globals__, alive=lambda pid: next(lives)):
    show["watch_owner"](4242, {"stream": stream}, pause=0, leave=left.append)
assert stream.ended and left == [0] and next(lives, None) is None, "所有者の cmux が終了しても、常駐プロセスが残る"
left = []
with patch.dict(show["watch_owner"].__globals__, alive=lambda pid: False):
    show["watch_owner"](4242, {}, pause=0, leave=left.append)
assert left == [0], "接続先に接続していないあいだに cmux が終了すると、常駐プロセスが残る"
# ロックファイルには所有者の cmux の PID を書く。同じ cmux の常駐プロセスが動作していれば起動せず、前の cmux の常駐プロセスなら終了を待って引き継ぐ
import fcntl, threading, time
lock_path = Path(show["LOCK"])
lock_path.parent.mkdir(parents=True, exist_ok=True)
held = open(lock_path, "a+")
fcntl.flock(held, fcntl.LOCK_EX)
held.write("111"); held.flush()
assert show["take_lock"](111, wait=3, pause=0) is None, "同じ cmux の常駐プロセスが、もう 1 つ起動した"
threading.Timer(0.3, held.close).start()
mine = show["take_lock"](222, wait=20, pause=0.1)
assert mine is not None and lock_path.read_text() == "222", "前の cmux の常駐プロセスが終了しても、引き継がない"
mine.close()
# デコードできない文字を含む行で、常駐プロセスを終了させない
assert show["open_here"]("box", "\udcff not json") is False

# 手元の常駐プロセスは、接続先が書き込んだ URL を、その接続先のワークスペースのブラウザで開く
pick = show["workspace_for"]
spaces = json.loads(subprocess.run(["cmux", "workspace", "list", "--json"], capture_output=True, text=True).stdout)["workspaces"]
assert pick(spaces, "box", "/far/app/pkg/src") == "workspace:3", "最も近い場所のワークスペースを選んでいない"
assert pick(spaces, "box", "/far/app") == "workspace:2"
assert pick(spaces, "box", "/elsewhere") in ("workspace:2", "workspace:3"), "場所が一致しないときに、接続先のワークスペースを選んでいない"
assert pick(spaces, "nobody", "/far/app") is None, "接続していない接続先の URL に、ほかのワークスペースを選んだ"
first = {"url": "http://localhost:5000/tok-en_1AAAAAAAAAAAAAA/a%20b.png", "cwd": "/far/app/pkg", "at": time.time()}
Path(os.environ["SHOW_FEED"]).write_text(
    json.dumps(first) + "\n"
    + "not json\n"
    + json.dumps({"url": "https://example.com/", "cwd": "/far/app"}) + "\n")
show["listen"]("box", once=True)
assert log.read_text().split("\n")[:-1] == ["browser", "open", "http://localhost:5000/tok-en_1AAAAAAAAAAAAAA/a%20b.png", "--workspace", "workspace:3"], log.read_text()
# 接続し直すと、接続していないあいだの依頼を含む末尾の行を読み直す。開いた依頼は、常駐プロセスを再起動しても二度開かない
log.unlink()
late = dict(first, url="http://localhost:5000/lateAAAAAAAAAAAAAAAAAA/late.png")
stale = dict(first, url="http://localhost:5000/staleAAAAAAAAAAAAAAAAA/old.png", at=time.time() - show["IDLE_SECONDS"] - 60)
Path(os.environ["SHOW_FEED"]).write_text("".join(json.dumps(one) + "\n" for one in (stale, first, late)))
runpy.run_path("remote/show")["listen"]("box", once=True)
assert [line for line in log.read_text().split("\n") if line.startswith("http")] == [late["url"]], f"未処理の依頼だけを開いていない: {log.read_text()}"
# 開けなかった依頼は、次に接続したときに再試行する
log.unlink()
unopened = dict(first, url="http://localhost:5000/retryAAAAAAAAAAAAAAAAA/r.png")
Path(os.environ["SHOW_FEED"]).write_text(json.dumps(unopened) + "\n")
show["listen"]("nobody", once=True)
assert not log.exists(), log.read_text()
show["listen"]("box", once=True)
assert unopened["url"] in log.read_text(), "開けなかった依頼を再試行していない"
# 以前 show で開いたブラウザがあれば、分割を増やさずに、そのブラウザに表示する
Path(os.environ["SHOW_TREE"]).write_text(json.dumps({"windows": [{"workspaces": [{"panes": [{"surfaces": [
    {"ref": "surface:7", "type": "terminal", "url": None},
    {"ref": "surface:8", "type": "browser", "url": "http://localhost:3000/dashboard/settings"},
    {"ref": "surface:9", "type": "browser", "url": "http://localhost:4000/old-tokAAAAAAAAAAAAAAA/x.png"},
]}]}]}]}))
log.unlink()
Path(os.environ["SHOW_FEED"]).write_text(json.dumps({"url": "http://localhost:5000/tokAAAAAAAAAAAAAAAAAAA/b.png", "cwd": "/far/app", "at": time.time()}) + "\n")
show["listen"]("box", once=True)
assert log.read_text().split("\n")[:-1] == ["browser", "surface:9", "navigate", "http://localhost:5000/tokAAAAAAAAAAAAAAAAAAA/b.png"] * 2, f"再試行を求められたときに、同じブラウザで再試行していない: {log.read_text()}"
ssh = Path(str(log) + ".ssh").read_text()
assert "box" in ssh and "-F .cache/show/requests" in ssh and "tail -n 0 " not in ssh, ssh
print("ok")
PY

echo "== 別のマシンへのフォルダの同期 =="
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
/usr/bin/python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' remote/mirror.py || die "remote/mirror.py が Python として解析できない"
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
assert len(calls) == 2, f"初回に 2 つのフォルダを同期していない: {calls}"
shots = calls[0]
assert shots[-2:] == [str(home / "Pictures/Screenshots") + "/", "box:Pictures/Screenshots/"], shots
assert "-a" in shots and "--delete" not in shots, "接続先で作られたファイルを削除しうる引数を渡している"
assert "*.crdownload" in shots, "ダウンロード途中のファイルを除外していない"
assert any("BatchMode=yes" in a for a in shots), "パスワードの入力を求められて停止しうる"
assert calls[1][-1] == "box:Downloads/", calls[1]

log.unlink()
m["step"](state, "box", now=1003)
assert runs() == [], "変更が無いのに同期した"

(home / "Pictures/Screenshots/a b.png").write_text("x")
m["step"](state, "box", now=1006)
calls = [clean(c) for c in runs()]
assert len(calls) == 1 and calls[0][-1] == "box:Pictures/Screenshots/", f"変更があったフォルダだけを同期していない: {calls}"

log.unlink()
m["step"](state, "box", now=1006 + m["FULL_SECONDS"])
assert len(runs()) == 2, "サブフォルダの変更を反映するための定期的な全体の同期をしていない"

# 失敗したら、次の回に再試行する
log.unlink()
fail.write_text("")
(home / "Downloads/new.txt").write_text("x")
m["step"](state, "box", now=1310)
assert len(runs()) == 1
m["step"](state, "box", now=1313)
assert len(runs()) == 2, "失敗したフォルダを再試行していない"
fail.unlink()
m["step"](state, "box", now=1316)
log.unlink()
m["step"](state, "box", now=1319)
assert runs() == [], "成功したあと、変更が無いのに同期した"

# このマシンで削除したファイルは、送信したものだけを接続先でも削除する
removed = Path(os.environ["RSYNC_LOG"] + ".removed")
state = {}
(home / "Downloads/sub").mkdir()
(home / "Downloads/sub/deep file.txt").write_text("x")
(home / "Downloads/keep.txt").write_text("x")
m["step"](state, "box", now=9000)
assert not removed.exists(), "削除されたファイルが無いのに、接続先で削除しようとした"
(home / "Downloads/sub/deep file.txt").unlink()
(home / "Downloads/sub").rmdir()
(home / "Downloads/new.txt").unlink()
m["step"](state, "box", now=9003)
import json
asked = json.loads(removed.read_text())
gone = sorted(one[0] for one in asked)
assert gone == ["new.txt", "sub", "sub/deep file.txt"], f"接続先で削除する対象が、このマシンで削除したものと一致しない: {gone}"
assert [one[1:] for one in asked if one[0] == "sub"] == [[None, None]], asked
assert all(isinstance(one[1], int) and isinstance(one[2], int) for one in asked if one[0] != "sub"), f"送信したときのサイズと更新時刻が添えられていない: {asked}"
ssh_args = Path(os.environ["RSYNC_LOG"] + ".ssh").read_text()
assert "box" in ssh_args and "Downloads" in ssh_args, ssh_args
removed.unlink()
m["step"](state, "box", now=9006)
assert not removed.exists(), "一度削除したファイルを、再び削除しようとした"
# 記録は常駐プロセスを再起動しても残る
(home / "Downloads/keep.txt").unlink()
m["step"]({}, "box", now=9009)
assert [one[0] for one in json.loads(removed.read_text())] == ["keep.txt"], "再起動すると、送信したファイルの記録が失われる"
# 大文字と小文字だけを変えた名前は、接続先では同じファイルを指す。古い名前を削除すると、送信したばかりのファイルが消える
removed.unlink()
(home / "Downloads/Case.pdf").write_text("x")
m["step"]({}, "box", now=9012)
(home / "Downloads/Case.pdf").rename(home / "Downloads/case.pdf")
m["step"]({}, "box", now=9015)
assert not removed.exists(), f"名前の大文字と小文字を変えただけのファイルを削除しようとした: {removed.read_text()}"
# 読み取れないファイルが 1 つあるだけ（rsync の終了コード 23）で、同期を失敗にしない
partial = Path(os.environ["RSYNC_FAIL"] + ".partial")
partial.write_text("")
state23 = {}
(home / "Downloads/after-partial.txt").write_text("x")
m["step"](state23, "box", now=9016)
assert "Downloads" in state23, "一部を送信できなかっただけで失敗と見なし、再送信し続ける"
partial.unlink()
(home / "Downloads/after-partial.txt").unlink()
m["step"]({}, "box", now=9017)
assert [one[0] for one in json.loads(removed.read_text())] == ["after-partial.txt"]
removed.unlink()
# 読み取れないフォルダの中のファイルは「削除された」のではない。接続先のコピーを削除しない
(home / "Downloads/locked").mkdir()
(home / "Downloads/locked/inside.txt").write_text("x")
m["step"]({}, "box", now=9017.2)
(home / "Downloads/locked").chmod(0)
try:
    m["step"]({}, "box", now=9017.4)
    assert not removed.exists(), f"読み取れなくなったフォルダの中のファイルを、接続先で削除しようとした: {removed.read_text()}"
finally:
    (home / "Downloads/locked").chmod(0o755)
(home / "Downloads/locked/inside.txt").unlink()
(home / "Downloads/locked").rmdir()
m["step"]({}, "box", now=9017.6)
assert sorted(one[0] for one in json.loads(removed.read_text())) == ["locked", "locked/inside.txt"], "読み取れるようになったあと、削除が接続先に反映されない"
removed.unlink()
# 記録は接続先ごとに分ける。別の接続先で、送信していないファイルを削除させない
(home / "Downloads/case.pdf").unlink()
m["step"]({}, "other", now=9018)
assert not removed.exists(), "別の接続先へ送信したファイルを、この接続先で削除しようとした"
m["step"]({}, "box", now=9021)
removed.unlink()

# 接続先で実行する削除スクリプトの実際の動作。送信したときのままのファイルだけを削除する
import shutil, subprocess, tempfile
far = Path(tempfile.mkdtemp(dir=home))
box = far / "Downloads"
(box / "d").mkdir(parents=True)
(far / "outside").mkdir()
def put(path, text, mtime):
    path.write_text(text)
    os.utime(path, (mtime, mtime))
put(box / "same.txt", "abc", 1000)
put(box / "remade.txt", "abcdef", 2000)      # 接続先のエージェントが、同じ名前で作り直した
put(box / "touched.txt", "abc", 3000)        # サイズは同じで、書き換えられた
put(box / "d/in.txt", "abc", 1000)
put(far / "outside/victim.txt", "abc", 1000)
(box / "link").symlink_to(far / "outside")   # 接続先で、フォルダがリンクに置き換えられた
(box / "full").mkdir()
put(box / "full/theirs.txt", "x", 1)
ask = [["d/in.txt", 3, 1000], ["same.txt", 3, 1000], ["remade.txt", 3, 1000], ["touched.txt", 3, 1000],
       ["link/victim.txt", 3, 1000], ["../outside/victim.txt", 3, 1000], [str(far / "outside/victim.txt"), 3, 1000],
       ["d", None, None], ["full", None, None], ["link", None, None], ["missing", 1, 1]]
done = subprocess.run(["/usr/bin/python3", "-c", m["REMOVER"], "Downloads"], input=json.dumps(ask).encode(),
                      env={**os.environ, "HOME": str(far)}, capture_output=True)
assert done.returncode == 0, done.stderr
left = sorted(str(p.relative_to(far)) for p in far.rglob("*") if p.relative_to(far).parts[0] != "Library")  # Python が作成するキャッシュを除く
assert left == ["Downloads", "Downloads/full", "Downloads/full/theirs.txt", "Downloads/link", "Downloads/remade.txt",
                "Downloads/touched.txt", "outside", "outside/victim.txt"], f"削除してよいもの以外を削除したか、削除すべきものが残っている: {left}"
shutil.rmtree(far)

# 存在しないフォルダはスキップする
import shutil
shutil.rmtree(home / "Downloads")
log.unlink()
m["step"]({}, "box", now=1)
assert all(clean(c)[-1] != "box:Downloads/" for c in runs()), "存在しないフォルダを同期しようとした"
print("ok")
PY

echo "== サイドバーに表示する別のマシンの状態 =="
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
    # ブランチは、その接続先に接続しているワークスペースの分だけを、ワークスペースの ID（小文字）で渡す
    payload = feed["remote_payload"](status("box"), listing["workspaces"])
    assert payload == {"name": "box", "up": True, "cpu": {"pct": 7}, "git": {"aa": ["feat", True]}}, payload
    args = log.read_text().splitlines()
    # 接続先では、このファイルそのものを標準入力から渡して実行する。場所は 1 つずつクォートして渡す
    assert args[-2:] == ["box", "/usr/bin/python3 - --probe /home/u/gone '/home/u/my app'"], args[-2:]
    assert "BatchMode=yes" in args, "パスワードの入力を求められて停止しうる"
    assert Path(str(log) + ".stdin").read_text() == Path("cmux/sidebar-feed.py").read_text(), "接続先で実行するスクリプトが期待と異なる"
    # 接続できないときや応答を解析できないときは、停止中だと伝える（表示を消さない）
    for mode in ("down", "broken"):
        os.environ["SSH_MODE"] = mode
        assert status("box") == {"name": "box", "up": False}, mode
    with patch("subprocess.run", side_effect=subprocess.TimeoutExpired("ssh", 1)):
        assert status("box") == {"name": "box", "up": False}, "タイムアウト時の値が期待と異なる"

# 接続先で収集する値
assert feed["disk"]() == {"pct": 75}, feed["disk"]()
readings = {"ioreg": '    "PerformanceStatistics" = {"Tiled Scene Bytes"=0,"Device Utilization %"=37,"Renderer Utilization %"=12}\n',
            "sysctl": "total = 9216.00M  used = 2048.00M  free = 7168.00M  (encrypted)\n"}
with patch.dict(g, sh=lambda *cmd, **kwargs: readings.get(cmd[0], "")):
    assert feed["gpu"]() == {"pct": 37}, feed["gpu"]()
    # スワップは、上限ではなく物理メモリ（ここでは 8 GB）に対する割合
    assert feed["swap"](8 * 1024 ** 3) == {"pct": 25}, feed["swap"](8 * 1024 ** 3)
    assert feed["swap"](1024 ** 3) == {"pct": 100}, "物理メモリより多いスワップが 100% を超えた"
    assert feed["swap"](0) is None
with patch.dict(g, sh=lambda *cmd, **kwargs: ""):
    assert feed["gpu"]() is None and feed["swap"](8 * 1024 ** 3) is None, "取得できないときに値を返した"
repo = Path(os.environ["HOME"]) / "probe-repo"
repo.mkdir()
subprocess.run(["git", "-C", str(repo), "init", "-q", "-b", "feat/x"], check=True)
assert feed["git_state"](str(repo)) == ["feat/x", False], feed["git_state"](str(repo))
(repo / "a").write_text("a")
assert feed["git_state"](str(repo)) == ["feat/x", True], "未コミットの変更を検出していない"
assert feed["git_state"](os.environ["HOME"] + "/nowhere") is None
ticks = iter([(("en0", 1000, 500), 10.0), (("en0", 3000, 1000), 12.0)])
agents = [{"phase": "busy"}, {"phase": "idle"}, {"phase": "waiting"}]
containers = {"n": 2, "cpu": 5, "mem": 300, "cap": 8000, "top": [["a", 2, 300]], "more": 0, "disk": None}
with patch.dict(g, net_sample=lambda: next(ticks), cpu=lambda cores: {"pct": 3}, memory=lambda total: {"pct": 40},
                swap=lambda total: {"pct": 12}, gpu=lambda: {"pct": 9},
                agent_states=lambda: agents, docker_usage=lambda disk=True, patience=None: dict(containers)), \
     patch("time.sleep"):
    found = feed["probe"]([str(repo), "/nowhere"])
assert found == {"cpu": {"pct": 3}, "mem": {"pct": 40}, "swap": {"pct": 12}, "gpu": {"pct": 9}, "disk": {"pct": 75},
                 "net": {"down": 8000, "up": 2000},
                 "agents": agents, "docker": {"n": 2, "cpu": 5, "mem": 300, "cap": 8000, "top": [["a", 2, 300]], "more": 0},
                 "git": {str(repo): ["feat/x", True]}}, found

# 接続先の Docker が応答しなくても、ほかの値は返す（例外で終了すると、マシンごと停止しているように見える）
def hung(disk=True, patience=None):
    raise subprocess.TimeoutExpired("docker", 1)
ticks = iter([(("en0", 1000, 500), 10.0), (("en0", 3000, 1000), 12.0)])
with patch.dict(g, net_sample=lambda: next(ticks), cpu=lambda cores: {"pct": 3}, memory=lambda total: {"pct": 40},
                agent_states=lambda: None, docker_usage=hung), \
     patch("time.sleep"):
    found = feed["probe"]([])
assert found["cpu"] == {"pct": 3} and "docker" not in found, found
# 接続先の Git が遅くても、締め切りまでに取得できた値は返す
import threading, time
never = threading.Event()
def git_state(directory):
    if directory == "/slow":
        never.wait(30)
    return ["main", False]
started = time.monotonic()
with patch.dict(g, PROBE_SECONDS=1.5, counters=lambda: None, cpu=lambda cores: {"pct": 3}, memory=lambda total: {"pct": 40},
                agent_states=lambda: None, docker_usage=lambda disk=True, patience=None: None, git_state=git_state):
    found = feed["probe"](["/slow", "/fast"])
never.set()
assert time.monotonic() - started < 5, "遅い Git を締め切りのあとも待った"
assert found["cpu"] == {"pct": 3} and found["git"] == {"/fast": ["main", False]}, found
# 締め切りは、接続にかかる時間を足しても、手元の待ち時間の上限より短い
assert feed["PROBE_SECONDS"] + 5 < feed["REMOTE_TIMEOUT"], feed["PROBE_SECONDS"]
# 接続先では、手元の待ち時間の上限（REMOTE_TIMEOUT）より短い時間で諦める
waits = []
def slow(cmd, **kwargs):
    waits.append(kwargs.get("timeout"))
    raise subprocess.TimeoutExpired(cmd, kwargs.get("timeout"))
with patch("shutil.which", return_value="/bin/docker"), patch("subprocess.run", side_effect=slow):
    try:
        feed["docker_usage"](patience=feed["PROBE_PATIENCE"])
    except subprocess.TimeoutExpired:
        pass
assert waits == [feed["PROBE_PATIENCE"]] and 2 * feed["PROBE_PATIENCE"] + 5 < feed["REMOTE_TIMEOUT"], waits
# 状態を参照するだけの git は、エージェントの git とロックを取り合わない
seen = []
with patch.dict(g, sh=lambda *cmd, **kwargs: seen.append(cmd) or "x\n"):
    feed["git_state"]("/somewhere")
assert all("--no-optional-locks" in cmd for cmd in seen), seen
# 切れた接続を再利用し続けない
assert "ServerAliveInterval=5" in feed["SSH_OPTIONS"], feed["SSH_OPTIONS"]

# 集計の不具合は、続けて起きても 1 回だけログに残し、集計は続ける
class Stop(BaseException):
    pass
def fails():
    raise KeyError("壊れた集計")
rounds = iter([None, None, Stop()])
def pause(seconds):
    step = next(rounds)
    if step:
        raise step
log = Path(os.environ["HOME"]) / "feed.log"
with patch.dict(g, LOG=str(log)), patch("time.sleep", side_effect=pause):
    try:
        feed["Feed"](fails, 1, 1).run()
    except Stop:
        pass
text = log.read_text()
assert text.count("KeyError") == 1 and "in fails" in text, text

# 接続先を設定しているマシンでだけ、説明文に含める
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
    with patch.dict(g, sh=write, Feed=Now, cmux_pid=lambda: 1, take_lock=lambda host: True, carrier=lambda: (True, "anchor", []),
                    alive=lambda host: not notes, counters=lambda: None, battery=lambda: None, cpu=lambda cores: None,
                    memory=lambda total: None, tty_workspaces=lambda: None, agent_ports=lambda: None, agent_states=lambda: None,
                    github_counts=lambda: None, docker_usage=lambda: None, remote_status=lambda host: {"name": host, "up": True}), \
         patch("threading.Thread.start"), patch("time.sleep"):
        g["main"]()
    return notes.pop()

os.environ.pop("REMOTE_DEV_HOST", None)
assert "remote" not in collect(), "接続先が無いのに説明文に含めた"
os.environ["REMOTE_DEV_HOST"] = "box"
remote = collect()["remote"]
assert remote["name"] == "box" and remote["up"] and remote["at"] > 0, "接続先の状態が説明文に含まれない"
PY
rm "$STUB/ssh" "$STUB/df"

/usr/bin/python3 scripts/test-sidebar-feed.py
node scripts/test-fleet.js

echo "== 誤操作防止 =="
zsh -f scripts/test-guards.zsh .zshrc
zsh -f scripts/test-remote.zsh .zshrc < /dev/null

echo "== SSH の接続先であることを示すバッジ =="
# シェルのプロンプトと Claude Code のステータスラインは、SSH の接続先でだけ、ホスト名を先頭に表示する
badge_home="$TMP/badge"
mkdir -p "$badge_home"
prompt_of() {
    env -i HOME="$badge_home" PATH="$SAFE_PATH" "$@" zsh -f -c '
        prompt-pwd() { print -n "~/here"; }
        source "$1"; print -P -- "$PS1" | sed "s/$(printf "\\033")\\[[0-9;]*m//g"' zsh "$ROOT/.tachibanayu24.zsh-theme"
}
host="$(zsh -f -c 'print -P %m')"
[ "$(prompt_of SSH_CONNECTION=x | sed -n 2p)" = " $host  ~/here" ] || die "接続先のプロンプトにホスト名が無い: $(prompt_of SSH_CONNECTION=x)"
[ "$(prompt_of | sed -n 2p)" = "~/here" ] || die "手元のプロンプトが変わった: $(prompt_of)"
status_of() {
    echo '{"cwd":"/tmp/work","model":{"display_name":"M"}}' |
        env -i HOME="$badge_home" PATH="$SAFE_PATH:$(dirname "$(command -v jq)")" "$@" /bin/bash "$ROOT/claude/statusline.sh" | sed $'s/\033\\[[0-9;]*m//g'
}
case "$(status_of SSH_CONNECTION=x)" in " $(hostname -s)  M · "*work) ;; *) false ;; esac || die "接続先のステータスラインにホスト名が無い: $(status_of SSH_CONNECTION=x)"
case "$(status_of)" in "M · "*work) ;; *) false ;; esac || die "手元のステータスラインが変わった: $(status_of)"
echo "ok"

echo "== 新しい HOME へのインストール =="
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
    # エージェントへの指示は、すべてのマシンにインストールされる
    assert_link "$home/.codex/AGENTS.md" "$ROOT/agents/AGENTS.md"
    assert_link "$home/.gemini/GEMINI.md" "$ROOT/agents/AGENTS.md"
    assert_link "$home/.claude/CLAUDE.md" "$ROOT/agents/AGENTS.md"
    assert_link "$home/.claude/statusline.sh" "$ROOT/claude/statusline.sh"
    assert_link "$home/.claude/settings.json" "$ROOT/claude/settings.json"
    assert_link "$home/.claude/hooks/rm-rewrite.mjs" "$ROOT/claude/hooks/rm-rewrite.mjs"
    assert_link "$home/.claude/hooks/command-guard.mjs" "$ROOT/claude/hooks/command-guard.mjs"
    assert_link "$home/.claude/hooks/cmux-stop.mjs" "$ROOT/claude/hooks/cmux-stop.mjs"
    assert_link "$home/.claude/hooks/chrome-profile.mjs" "$ROOT/claude/hooks/chrome-profile.mjs"
    assert_link "$home/.codex/hooks.json" "$ROOT/codex/hooks.json"
    assert_link "$home/.claude/skills/local-cleanup" "$ROOT/agents/skills/local-cleanup"
    assert_link "$home/.agents/skills/local-cleanup" "$ROOT/agents/skills/local-cleanup"
    assert_link "$home/.claude/skills/pcloud" "$ROOT/agents/skills/pcloud"
    assert_link "$home/.agents/skills/pcloud" "$ROOT/agents/skills/pcloud"
    assert_link "$home/.local/bin/show" "$ROOT/remote/show"
    assert_link "$home/.local/bin/agent-sessions" "$ROOT/remote/agent-sessions"
    assert_link "$home/.local/bin/remote-tidy" "$ROOT/remote/tidy"
    [ "$(sort "$home/.codex/config.toml")" = "$(printf '%s\n' 'model = "gpt-6.3-astra"' 'model_reasoning_effort = "medium"' 'personality = "pragmatic"' 'project_doc_fallback_filenames = ["CLAUDE.md"]')" ] || die "Codex の設定が書き込まれていない: $mode"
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
        [ ! -e "$home/.config/ghostty" ] || die "--headless で GUI の設定がインストールされた"
        [ ! -e "$home/.config/cmux" ] || die "--headless で GUI の設定がインストールされた"
        [ ! -e "$home/.config/karabiner" ] || die "--headless で GUI の設定がインストールされた"
        [ ! -e "$home/Library/Application Support/Code/User/settings.json" ] || die "--headless で VSCode の設定がインストールされた"
    fi

    # 2 回目は HOME の内容が何も変わらない
    snapshot "$home" > "$TMP/before.txt"
    install "$home" ${flags[@]+"${flags[@]}"} > "$TMP/second.log"
    snapshot "$home" > "$TMP/after.txt"
    diff "$TMP/before.txt" "$TMP/after.txt" > /dev/null || { diff "$TMP/before.txt" "$TMP/after.txt" || true; die "2 回目の実行で HOME が変わった: $mode"; }
    echo "ok: $mode"
done

echo "== Docker Desktop のメモリ =="
# 実機のメモリと Docker Desktop の有無に左右されないよう、sysctl と pgrep をスタブにする
docker_stub="$TMP/docker-stub"
mkdir -p "$docker_stub"
printf '#!/bin/sh\necho "${FAKE_MEMSIZE}"\n' > "$docker_stub/sysctl"
printf '#!/bin/sh\n[ "${FAKE_DOCKER_RUNNING:-0}" = 1 ]\n' > "$docker_stub/pgrep"
chmod +x "$docker_stub/sysctl" "$docker_stub/pgrep"
docker_install() { # HOME 実メモリ(GiB) 起動中か [引数...]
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
# 設定済みの値は、計算結果と異なっていても変更しない
home="$TMP/docker-32"
settings="$home/Library/Group Containers/group.com.docker/settings-store.json"
echo '{"MemoryMiB": 24576}' > "$settings"
docker_install "$home" 32 0 > "$TMP/docker.log" 2>&1 || die "install.sh が失敗した"
[ "$(memory_of "$settings")" = 24576 ] || die "手動で設定したメモリを書き換えた"
grep -q "✓ Docker Desktop のメモリ（24576 MiB）" "$TMP/docker.log" || die "現在の値を表示していない"
# 起動中は書き換えず、未完了の設定があることを終了コードで伝える
echo '{"AutoStart": false}' > "$settings"
if docker_install "$home" 32 1 > "$TMP/docker.log" 2>&1; then
    die "Docker Desktop が起動中で設定できなかったのに、終了コードが 0"
fi
[ "$(memory_of "$settings")" = none ] || die "Docker Desktop の起動中に設定を書き換えた"
grep -q "Docker Desktop を終了してから再実行すると 16384 MiB になります" "$TMP/docker.log" || die "必要な操作を伝えていない"
# 設定が無い（まだ起動していない）、--headless、--check、--dry-run では設定を変更しない
rm "$settings"
docker_install "$home" 32 0 > "$TMP/docker.log" 2>&1 || die "設定が無いだけで失敗した"
[ ! -e "$settings" ] || die "存在しない設定ファイルを作成した"
grep -q "Docker Desktop を一度起動してから再実行してください" "$TMP/docker.log" || die "起動が必要なことを伝えていない"
for flag in --headless --check --dry-run; do
    echo '{"AutoStart": false}' > "$settings"
    docker_install "$home" 32 0 "$flag" > /dev/null 2>&1 || die "install.sh が失敗した: $flag"
    [ "$(memory_of "$settings")" = none ] || die "$flag で Docker Desktop の設定を書き換えた"
done
echo "ok"

echo "== --check は不一致を検出し、何も変更しない =="
home="$TMP/fresh-headless"
install "$home" --headless --check > /dev/null
# アプリがリンクを実ファイルに置き換えた状況
rm "$home/.claude/CLAUDE.md"
echo "added by a tool" > "$home/.claude/CLAUDE.md"
rm "$home/.gitconfig"
snapshot "$home" > "$TMP/before.txt"
if HOME="$home" PATH="$SAFE_PATH" /bin/bash "$ROOT/install.sh" --headless --check > "$TMP/check.log" 2>&1; then
    die "不一致があるのに --check の終了コードが 0"
fi
snapshot "$home" > "$TMP/after.txt"
diff "$TMP/before.txt" "$TMP/after.txt" > /dev/null || die "--check が HOME を変更した"
grep -q "実ファイルになっています: $home/.claude/CLAUDE.md" "$TMP/check.log" || die "リンクが実ファイルに置き換わったことを報告していない"
grep -q "リンクがありません: $home/.gitconfig" "$TMP/check.log" || die "無くなったリンクを報告していない"
# 再実行すると、追記された内容は退避され、リンクに戻る
install "$home" --headless > /dev/null
grep -rqx "added by a tool" "$home/.dotfiles-backup" || die "実ファイルに書かれた内容が退避されていない"
install "$home" --headless --check > /dev/null
echo "ok"

echo "== Antigravity のフックの設定に、ほかのツールの定義を残して混ぜ込む =="
home="$TMP/fresh-headless"
hooks="$home/.gemini/config/hooks.json"
grep -q '"agent-notifier"' "$hooks" || die "Antigravity のフックの定義が書き込まれていない"
[ ! -L "$hooks" ] || die "Antigravity のフックの設定がリンクになっている"
# cmux が自分の定義を書き込み、リポジトリの定義が古くなった状況
echo '{"cmux": {"Stop": [{"command": "cmux hook"}]}, "agent-notifier": {"Stop": []}}' > "$hooks"
if HOME="$home" PATH="$SAFE_PATH" /bin/bash "$ROOT/install.sh" --headless --check > "$TMP/agy.log" 2>&1; then
    die "リポジトリと異なるフックの定義を --check が検出しなかった"
fi
grep -q '"Stop": \[\]' "$hooks" || die "--check が Antigravity のフックの設定を書き換えた"
install "$home" --headless > /dev/null
grep -q "cmux hook" "$hooks" || die "ほかのツールの定義が消えた"
grep -q "agent-notifier-hook.mjs agy" "$hooks" || die "リポジトリの定義に合わせていない"
install "$home" --headless --check > /dev/null || die "混ぜ込んだあとも、不一致として報告した"
# パーミッションを広げず、リンクはリンクのまま退避する
chmod 600 "$hooks"
echo '{"cmux": {}}' > "$hooks"
install "$home" --headless > /dev/null
[ "$(stat -f %Lp "$hooks")" = 600 ] || die "Antigravity のフックの設定のパーミッションを広げた"
rm "$hooks"
ln -s "$TMP/no-such-hooks.json" "$hooks"
install "$home" --headless > /dev/null
[ ! -L "$hooks" ] && grep -q '"agent-notifier"' "$hooks" || die "切れたリンクを、設定に置き換えていない"
find "$home/.dotfiles-backup" -name hooks.json -type l | grep -q . || die "リンクをリンクのまま退避していない"
echo "ok"

echo "== cmux が記録した承認を削除しない =="
home="$TMP/fresh-desktop"
config="$home/.config/cmux/cmux.json"
approve() { # cmux と同じように、リンクを、承認を追記した実ファイルに置き換える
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
install "$home" --check > /dev/null || die "承認だけの違いを、不一致として報告した"
install "$home" > /dev/null
cmp -s "$config" "$TMP/cmux-before.json" || die "承認だけが違う cmux.json を書き換えた"
approve '{"stale": true}'
if HOME="$home" PATH="$SAFE_PATH" /bin/bash "$ROOT/install.sh" --check > "$TMP/cmux.log" 2>&1; then
    die "リポジトリと異なる cmux.json を --check が検出しなかった"
fi
approved && grep -q '"stale"' "$config" || die "--check が cmux.json を書き換えた"
install "$home" > /dev/null
approved || die "cmux の承認が消えた"
! grep -q '"stale"' "$config" || die "cmux.json がリポジトリの設定と一致していない"
grep -rq '"stale"' "$home/.dotfiles-backup" || die "元の cmux.json が退避されていない"
install "$home" --check > /dev/null || die "リポジトリの設定に合わせた直後の cmux.json を、不一致として報告した"
echo "ok"

echo "== Codex の設定は、不足している項目だけを追加する =="
home="$TMP/codex"
config="$home/.codex/config.toml"
mkdir -p "$home/.codex"
# テーブルの中にある同じ名前の項目は、トップレベルの設定ではない
printf 'model = "x"\n\n[other]\nproject_doc_fallback_filenames = ["A.md"]\n' > "$config"
chmod 600 "$config"
cp "$config" "$TMP/codex-before.toml"
for flag in --check --dry-run; do
    HOME="$home" PATH="$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew --headless "$flag" > "$TMP/codex.log" 2>&1 || true
    cmp -s "$config" "$TMP/codex-before.toml" || die "$flag で Codex の設定を書き換えた"
    [ "$flag" != --check ] || grep -q "Codex の設定に項目がありません" "$TMP/codex.log" || die "--check が、不足している Codex の設定を報告していない"
done
install "$home" --headless > /dev/null
grep -qx 'project_doc_fallback_filenames = \["CLAUDE.md"\]' "$config" || die "Codex の設定を追加していない"
grep -qx 'model_reasoning_effort = "medium"' "$config" || die "Codex の推論の強さを追加していない"
# 手動で設定したモデルは変更せず、追加した行以外は元のまま
[ "$(grep -c '^model = ' "$config")" = 1 ] || die "手動で設定した Codex のモデルに、別の行を追加した"
tail -n +4 "$config" | cmp -s - "$TMP/codex-before.toml" || die "Codex のほかの設定が変わった"
[ "$(stat -f %Lp "$config")" = 600 ] || die "Codex の設定ファイルのパーミッションが変わった"
# 手動で設定した値は変更しない
printf '%s\n' 'project_doc_fallback_filenames = ["TEAM.md"]' 'model = "mine"' 'model_reasoning_effort = "high"' 'personality = "friendly"' > "$config"
cp "$config" "$TMP/codex-mine.toml"
install "$home" --headless > /dev/null
cmp -s "$config" "$TMP/codex-mine.toml" || die "手動で設定した Codex の設定を書き換えた"
# 設定が無いマシンでは、モデルも追加する
rm "$config"
install "$home" --headless > /dev/null
grep -qx 'model = "gpt-6.3-astra"' "$config" || die "Codex のモデルを追加していない"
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
[ "$(readlink "$bak/.zshrc")" = "elsewhere/zshrc" ] || die "元のリンクが、リンク先を保ったまま退避されていない"
[ "$(readlink "$bak/.gitconfig")" = "/nonexistent/gitconfig" ] || die "切れたリンクが退避されていない"
[ "$(cat "$home/elsewhere/zshrc")" = "other zshrc" ] || die "リンクが指していたファイルが変わった"
echo "ok"

echo "== 続けて実行しても退避したファイルが上書きされない =="
home="$TMP/collision"
mkdir -p "$home"
echo "first" > "$home/.zshrc"
install "$home" --headless > /dev/null
rm "$home/.zshrc"
echo "second" > "$home/.zshrc"                   # アプリがリンクを実ファイルに置き換えた状況
install "$home" --headless > /dev/null
[ "$(ls "$home/.dotfiles-backup" | wc -l | tr -d ' ')" = 2 ] || die "退避先が実行ごとに分かれていない"
grep -rqx "first" "$home/.dotfiles-backup" || die "1 回目に退避したファイルが失われた"
grep -rqx "second" "$home/.dotfiles-backup" || die "2 回目に退避したファイルが無い"
echo "ok"

echo "== リンクを作成できなかったら元に戻す =="
home="$TMP/lnfail"
mkdir -p "$home"
echo "keep me" > "$home/.zshrc"
printf '#!/bin/sh\nexit 1\n' > "$STUB/ln"; chmod +x "$STUB/ln"
if HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew --headless > "$TMP/lnfail.log" 2>&1; then
    die "リンクの作成に失敗したのに終了コードが 0"
fi
rm "$STUB/ln"
[ ! -L "$home/.zshrc" ] && [ "$(cat "$home/.zshrc")" = "keep me" ] || die "失敗した後、元のファイルが戻っていない"
echo "ok"

echo "== リポジトリがホームにある場合 =="
home="$TMP/homerepo"
mkdir -p "$home"
tar cf - --exclude .git . | (cd "$home" && tar xf -)
HOME="$home" PATH="$SAFE_PATH" /bin/bash "$home/install.sh" --no-brew --headless > /dev/null 2> "$TMP/homerepo.err"
[ ! -s "$TMP/homerepo.err" ] || { cat "$TMP/homerepo.err"; die "標準エラーに出力があった"; }
[ -f "$home/.zshrc" ] && [ ! -L "$home/.zshrc" ] || die ".zshrc が自分自身へのリンクに置き換わった"
cmp -s "$home/.zshrc" "$ROOT/.zshrc" || die ".zshrc の内容が変わった"
echo "ok"

echo "== dry-run は何も作成せず、code も呼び出さない =="
home="$TMP/dry"
mkdir -p "$home"
printf '#!/bin/sh\necho called >> "%s/code-called"\n' "$TMP" > "$STUB/code"; chmod +x "$STUB/code"
HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew --dry-run > /dev/null
[ -z "$(ls -A "$home")" ] || die "dry-run がファイルを作成した"
[ ! -e "$TMP/code-called" ] || die "dry-run が code コマンドを呼び出した"
echo "ok"

echo "== VSCode 拡張のインストールの失敗は終了コードに反映される =="
home="$TMP/ext"
mkdir -p "$home"
cat > "$STUB/code" <<'CODE'
#!/bin/sh
[ "$1" = "--list-extensions" ] && exit 0
[ "$2" = "esbenp.prettier-vscode" ] && exit 1
exit 0
CODE
if HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew > "$TMP/ext.log" 2>&1; then
    die "拡張のインストールに失敗したのに終了コードが 0"
fi
grep -q "esbenp.prettier-vscode" "$TMP/ext.log" || die "失敗した拡張の名前が表示されていない"
if grep -q "✓ VSCode 拡張" "$TMP/ext.log"; then die "失敗したのに成功と表示された"; fi
assert_link "$home/.zshrc" "$ROOT/.zshrc"       # 失敗があってもリンクの作成は完了している
rm "$STUB/code"
echo "ok"

echo "== 標準入力からの実行（curl | bash と同じ形） =="
# git のスタブ: clone されたら、このリポジトリの内容をコピーする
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

# --check は、リポジトリが無ければ取得せずに、確認できないことを伝えて失敗する
home="$TMP/pipe-check"
mkdir -p "$home"
if HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash -s -- --check < install.sh > "$TMP/pipe-check.log" 2>&1; then
    die "リポジトリが無いのに --check の終了コードが 0"
fi
[ -z "$(ls -A "$home")" ] || die "標準入力から実行した --check がファイルを作成した"
grep -q "リポジトリがありません" "$TMP/pipe-check.log" || die "リポジトリが無いことを報告していない"

# 既に古いバージョンが存在したら、それを実行せずに中止する
home="$TMP/pipe-old"
old="$home/Workspace/tachibanayu24/.dotfiles"
mkdir -p "$old"
printf '#!/bin/sh\necho ran >> "%s/old-ran"\n' "$TMP" > "$old/install.sh"; chmod +x "$old/install.sh"
touch "$old/Brewfile"
if HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash -s -- --headless --no-brew < install.sh > "$TMP/pipe-old.log" 2>&1; then
    die "古いバージョンがあるのに終了コードが 0"
fi
[ ! -e "$TMP/old-ran" ] || die "古いバージョンの install.sh を実行した"

# 標準入力からでも --help が表示される
HOME="$TMP/pipe" PATH="$SAFE_PATH" /bin/bash -s -- --help < install.sh | grep -q -- "--headless" || die "標準入力からの --help が壊れている"
echo "ok"

echo "== macOS の設定 =="
/bin/bash -n macos/defaults.sh
# 本物の設定を変更しないよう、defaults と killall をスタブにする。スタブの defaults は値をファイルに保存し、本物と同じ書式で返す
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
    else: sys.exit("スタブの defaults が対応していない型: " + kind)
    plistlib.dump(data, open(path, "wb"))
else:
    sys.exit("スタブの defaults が対応していないサブコマンド: " + cmd)
DEFAULTS
printf '#!/bin/sh\necho "$@" >> "%s/killall.log"\n' "$md" > "$md/bin/killall"
chmod +x "$md/bin/defaults" "$md/bin/killall"
fake_value() { # ドメイン キー... → スタブの defaults が保持している値
    /usr/bin/python3 -c 'import plistlib, sys
v = plistlib.load(open(sys.argv[1] + "/" + sys.argv[2] + ".plist", "rb"))
for k in sys.argv[3:]: v = v[k]
print(v)' "$md/db" "$@"
}
fake_set() { PATH="$md/bin:$SAFE_PATH" FAKE_DEFAULTS_DB="$md/db" defaults write "$@"; rm -f "$md/db/.writes"; }
# 新しいマシンと同じく、ショートカットは既定値のまま（すべて有効）から始める
fake_set com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 27 '<dict><key>enabled</key><true/></dict>'
fake_set com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 64 '<dict><key>enabled</key><true/></dict>'
macos_defaults() { HOME="$md/home" PATH="$md/bin:$SAFE_PATH" FAKE_DEFAULTS_DB="$md/db" /bin/bash "$ROOT/macos/defaults.sh" "$@"; }

# --check は何も変更せずに、値の異なる設定を一覧表示し、終了コード 1 で終了する
if macos_defaults --check > "$md/check.log" 2>&1; then die "設定が異なるのに --check の終了コードが 0"; fi
grep -q "differs com.apple.dock orientation" "$md/check.log" || { cat "$md/check.log"; die "--check が値の異なる設定を表示していない"; }
[ ! -e "$md/db/.writes" ] || die "--check が設定を書き込んだ"
[ ! -e "$md/home/Pictures" ] || die "--check がディレクトリを作成した"

# 実行すると設定が適用され、設定を変更したアプリだけが再起動する
macos_defaults > "$md/apply.log" 2>&1 || { cat "$md/apply.log"; die "macos/defaults.sh が失敗した"; }
[ "$(fake_value com.apple.dock orientation)" = "left" ] || die "Dock の位置が設定されていない"
[ "$(fake_value NSGlobalDomain KeyRepeat)" = "2" ] || die "キーリピートが設定されていない"
[ "$(fake_value com.apple.dock autohide)" = "True" ] || die "真偽値が設定されていない"
[ "$(fake_value NSGlobalDomain AppleLanguages)" = "['en-JP', 'ja-JP']" ] || die "配列が設定されていない"
[ "$(fake_value currentHost:com.apple.Spotlight MenuItemHidden)" = "True" ] || die "-currentHost の設定が書き込まれていない"
# Spotlight を開くショートカット（64）を無効にする。ほかのショートカットの割り当ては残す
[ "$(fake_value com.apple.symbolichotkeys AppleSymbolicHotKeys 64 enabled)" = "False" ] || die "Spotlight のショートカットが無効になっていない"
[ "$(fake_value com.apple.symbolichotkeys AppleSymbolicHotKeys 27 enabled)" = "True" ] || die "関係のないショートカットを変更した"
[ -d "$md/home/Pictures/Screenshots" ] || die "スクリーンショットの保存先を作成していない"
grep -qx "Dock" "$md/killall.log" || die "Dock を再起動していない"
grep -q "再ログイン後に反映されます" "$md/apply.log" || die "再ログインが必要なことを伝えていない"
macos_defaults --check > /dev/null 2>&1 || die "適用した直後の --check の終了コードが 0 ではない"

# 2 回目は何も書き込まず、何も再起動しない
rm "$md/db/.writes" "$md/killall.log"
macos_defaults > "$md/again.log" 2>&1 || die "2 回目の実行が失敗した"
[ ! -e "$md/db/.writes" ] || { cat "$md/db/.writes"; die "2 回目の実行で設定を書き込んだ"; }
[ ! -e "$md/killall.log" ] || die "2 回目の実行でアプリを再起動した"

# 1 つだけ異なるときは、その設定だけを修正し、関係するアプリだけを再起動する
fake_set com.apple.dock orientation -string bottom
macos_defaults > /dev/null 2>&1 || die "設定を修正する実行が失敗した"
[ "$(cat "$md/db/.writes")" = "com.apple.dock orientation" ] || die "値が一致している設定まで書き込んだ"
[ "$(cat "$md/killall.log")" = "Dock" ] || die "関係のないアプリを再起動した"

# 標準入力からも実行できる（リポジトリを持たないユーザーに SSH 越しで適用できる）
fake_set com.apple.dock orientation -string bottom
HOME="$md/home" PATH="$md/bin:$SAFE_PATH" FAKE_DEFAULTS_DB="$md/db" /bin/bash -s < macos/defaults.sh > /dev/null 2>&1 || die "標準入力からの実行が失敗した"
[ "$(fake_value com.apple.dock orientation)" = "left" ] || die "標準入力からの実行で設定が適用されない"
HOME="$md/home" PATH="$md/bin:$SAFE_PATH" FAKE_DEFAULTS_DB="$md/db" /bin/bash -s -- --help < macos/defaults.sh | grep -q -- "--check" || die "標準入力からの --help が壊れている"
if macos_defaults --nope > /dev/null 2>&1; then die "不明な引数を渡したのに終了コードが 0"; fi
echo "ok"

echo "== cmux のフックの取り込み =="
# cmux ssh の接続先で状態と通知を表示するフックは、設定がリンクだと cmux 自身では追加できない。cmux/sync-hooks.py が取り込む
ch="$TMP/cmux-hooks"
mkdir -p "$ch/repo/claude" "$ch/repo/codex" "$ch/bin"
cat > "$ch/bin/cmux-tui" <<'STUB'
#!/usr/bin/env python3
# スタブ: 本物と同じく、HOME の下の設定にフックを書き込む。FAKE_EVENTS で書き込むイベントを変更できる
import json, os, sys
assert sys.argv[1:] == ["agent", "hook", "install", "claude", "codex"], sys.argv
home = os.environ["HOME"]
# 本物は、設定の場所を指定する環境変数があれば HOME より優先する
places = {"claude": os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(home, ".claude"), "codex": os.environ.get("CODEX_HOME") or os.path.join(home, ".codex")}
data = os.environ.get("XDG_DATA_HOME") or os.path.join(home, ".local/share")
bin_dir = os.path.join(data, "cmux-tui/bin")
os.makedirs(bin_dir, exist_ok=True)
with open(os.path.join(bin_dir, "cmux-tui-hook"), "w") as f:
    f.write("original\n")
def entry(agent, event):
    if event == "Stop":
        return {"hooks": [{"command": """h=${CMUX_TUI_HOOK:-};"${h:-:}" '%s' 'Stop' 2>/dev/null||:;echo {};#cmux-tui-journal-hook""" % agent, "timeout": 5, "type": "command"}]}
    return {"hooks": [{"command": "\"${CMUX_TUI_HOOK:-:}\" '%s' '%s';#cmux-tui-journal-hook" % (agent, event), "timeout": 5, "type": "command"}]}
events = os.environ.get("FAKE_EVENTS", "Stop,Setup,PostToolUseFailure").split(",")
for agent, name in (("claude", "settings.json"), ("codex", "hooks.json")):
    os.makedirs(places[agent], exist_ok=True)
    with open(os.path.join(places[agent], name), "w") as f:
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
if sync_hooks --check > /dev/null 2>&1; then die "取り込んでいないのに --check の終了コードが 0"; fi
cp "$ch/repo/claude/settings.json" "$ch/before.json"
sync_hooks --check > /dev/null 2>&1 || true
cmp -s "$ch/repo/claude/settings.json" "$ch/before.json" || die "--check が設定を書き換えた"
sync_hooks > /dev/null || die "フックの取り込みが失敗した"
[ "$(hook_commands "$ch/repo/claude/settings.json")" = "PostToolUseFailure:\"\${CMUX_TUI_HOOK:-:}\" 'claude' 'PostToolUseFailure' Setup:\"\${CMUX_TUI_HOOK:-:}\" 'claude' 'Setup' Stop:mine|h=\${CMUX_TUI_HOOK:-}" ] || die "Claude Code のフックが期待と異なる: $(hook_commands "$ch/repo/claude/settings.json")"
[ "$(hook_commands "$ch/repo/codex/hooks.json")" = "PostToolUseFailure:\"\${CMUX_TUI_HOOK:-:}\" 'codex' 'PostToolUseFailure' Setup:\"\${CMUX_TUI_HOOK:-:}\" 'codex' 'Setup' Stop:h=\${CMUX_TUI_HOOK:-}" ] || die "Codex のフックが期待と異なる"
node scripts/test-cmux-stop.mjs "$ch/repo"
grep -q '"model": "x"' "$ch/repo/claude/settings.json" || die "フック以外の設定が消えた"
# 手書きのフックを cmux のあとに追加しても、取り込み直すたびに順番が変わって差分にならないようにする
python3 - "$ch/repo/claude/settings.json" <<'PYTHON'
import json, sys
path = sys.argv[1]
with open(path) as f:
    config = json.load(f)
config["hooks"]["Stop"].reverse()
with open(path, "w") as f:
    json.dump(config, f, indent=2, ensure_ascii=False)
    f.write("\n")
PYTHON
filter="$ch/data/cmux-tui/bin/cmux-tui-hook"
mkdir -p "$(dirname "$filter")"
cp cmux/cmux-tui-hook "$filter"
XDG_DATA_HOME="$ch/data" sync_hooks --check > /dev/null || die "同じフックを登録済みなのに --check が差分を報告した"
cmp -s cmux/cmux-tui-hook "$filter" || die "--check が XDG_DATA_HOME のフィルターを上書きしました"
cp "$ch/repo/claude/settings.json" "$ch/after.json"
sync_hooks > /dev/null
cmp -s "$ch/repo/claude/settings.json" "$ch/after.json" || die "2 回目の取り込みで設定が変わった"
# cmux の更新でイベントが減ったら、古い cmux のフックは削除される。自分で書いたフックは残る
FAKE_EVENTS=Setup sync_hooks > /dev/null
[ "$(hook_commands "$ch/repo/claude/settings.json")" = "Setup:\"\${CMUX_TUI_HOOK:-:}\" 'claude' 'Setup' Stop:mine" ] || die "古い cmux のフックが残ったか、自分で書いたフックが消えた: $(hook_commands "$ch/repo/claude/settings.json")"
[ "$(hook_commands "$ch/repo/codex/hooks.json")" = "Setup:\"\${CMUX_TUI_HOOK:-:}\" 'codex' 'Setup'" ] || die "フックが無くなったイベントが残った"
[ ! -e "$ch/home/.claude" ] && [ ! -e "$ch/home/.codex" ] && [ ! -e "$ch/home/.local" ] || die "フックの取り込みが HOME の設定を変更した"
# 設定の場所を指定する環境変数があっても、その場所には書き込まない
CLAUDE_CONFIG_DIR="$ch/mine-claude" CODEX_HOME="$ch/mine-codex" sync_hooks --check > /dev/null 2>&1 || true
[ ! -e "$ch/mine-claude" ] && [ ! -e "$ch/mine-codex" ] || die "フックの取り込みが、環境変数で指定された設定を変更した"
if HOME="$ch/home" PATH="$SAFE_PATH" python3 cmux/sync-hooks.py --repo "$ch/repo" --cmux-tui "$ch/nope" > /dev/null 2>&1; then die "cmux-tui が無いのに終了コードが 0"; fi
echo "ok"

echo "すべてのテストに成功しました"
