#!/usr/bin/env python3
"""cmux がエージェントに入れるフックを、このリポジトリの設定に取り込む。

`cmux ssh` でつないだ先のセッションの状態と通知は、エージェントのフックから届く。cmux は接続のたびに
フックを入れようとするが、設定がシンボリックリンクだと「リンクは置き換えない」と拒否する。
このリポジトリは設定をリンクで配るので、代わりにここで取り込んでおく。

    cmux/sync-hooks.py           # 取り込む（cmux を更新したら流し直す）
    cmux/sync-hooks.py --check   # 取り込み直す必要があれば 1 で終わる

フックは cmux の端末の中で起動したエージェントでだけ働き、それ以外では何もしない。
Codex はフックが変わると信頼し直しを求めるので、取り込んだあとは各マシンの Codex で `/hooks` を開く。
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

MARK = "#cmux-tui-journal-hook"  # cmux が自分のフックの末尾に付ける印
TARGETS = (("claude", ".claude/settings.json", "claude/settings.json"),
           ("codex", ".codex/hooks.json", "codex/hooks.json"))


def find_cmux_tui(given):
    if given:
        return given
    bundled = os.environ.get("CMUX_BUNDLED_CLI_PATH")  # cmux の端末の中では、同梱の CLI の場所が入っている
    candidates = [os.path.join(os.path.dirname(bundled), "cmux-tui")] if bundled else []
    candidates += [shutil.which("cmux-tui"), os.path.expanduser("~/.local/bin/cmux-tui")]
    return next((c for c in candidates if c and os.access(c, os.X_OK)), None)


def generate(cmux_tui):
    """空のホームに cmux のフックを入れさせて、書かれた内容を読む。手元の設定には触らせない。"""
    with tempfile.TemporaryDirectory() as home:
        subprocess.run([cmux_tui, "agent", "hook", "install"] + [agent for agent, _, _ in TARGETS],
                       env=dict(os.environ, HOME=home), check=True, stdout=subprocess.DEVNULL)
        generated = {}
        for agent, written, _ in TARGETS:
            with open(os.path.join(home, written)) as f:
                generated[agent] = json.load(f)["hooks"]
        return generated


def is_cmux(hook):
    return MARK in hook.get("command", "")


def merge(hooks, generated):
    """cmux のフックだけを入れ替える。自分で書いたフックと、その順番は変えない。"""
    merged = {}
    for event, groups in hooks.items():
        kept = []
        for group in groups:
            rest = [h for h in group.get("hooks", []) if not is_cmux(h)]
            if rest:
                kept.append(dict(group, hooks=rest))
        if kept:
            merged[event] = kept
    for event in sorted(generated):
        merged.setdefault(event, []).extend(generated[event])
    return merged


def main():
    parser = argparse.ArgumentParser(description="cmux がエージェントに入れるフックを、このリポジトリの設定に取り込む")
    parser.add_argument("--check", action="store_true", help="書き換えず、取り込み直す必要があれば 1 で終わる")
    parser.add_argument("--cmux-tui", help="cmux-tui の場所（既定は cmux に同梱のもの）")
    parser.add_argument("--repo", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                        help=argparse.SUPPRESS)
    args = parser.parse_args()

    cmux_tui = find_cmux_tui(args.cmux_tui)
    if not cmux_tui or not os.access(cmux_tui, os.X_OK):
        sys.exit("cmux-tui が見つからない。cmux の端末の中で流すか、--cmux-tui で場所を渡す")
    generated = generate(cmux_tui)

    stale = []
    for agent, _, tracked in TARGETS:
        path = os.path.join(args.repo, tracked)
        with open(path) as f:
            before = f.read()
        config = json.loads(before)
        config["hooks"] = merge(config.get("hooks", {}), generated[agent])
        after = json.dumps(config, indent=2, ensure_ascii=False) + "\n"
        if after == before:
            continue
        stale.append(tracked)
        if not args.check:
            with open(path, "w") as f:
                f.write(after)

    if not stale:
        print("cmux のフックはそろっている")
    elif args.check:
        print("取り込み直す: " + "、".join(stale))
        sys.exit(1)
    else:
        print("取り込んだ: " + "、".join(stale))
        print("Codex のフックが変わったら、各マシンの Codex で /hooks を開いて信頼し直す")


if __name__ == "__main__":
    main()
