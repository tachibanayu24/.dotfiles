#!/usr/bin/env python3
"""cmux がエージェントに追加するフックを、このリポジトリの設定に取り込む。

`cmux ssh` で接続した先のセッションの状態と通知は、エージェントのフックから届く。cmux は接続のたびに
フックを追加しようとするが、設定がシンボリックリンクだと「リンクは置き換えない」と拒否する。
このリポジトリは設定をリンクで配布するので、代わりにこのスクリプトで取り込んでおく。

    cmux/sync-hooks.py           # 取り込む（cmux を更新したら再実行する）
    cmux/sync-hooks.py --check   # 取り込み直す必要があれば終了コード 1 で終了する

フックは cmux の端末の中で起動したエージェントでだけ動作し、それ以外では何もしない。
Codex はフックが変わると再度信頼するよう求めるので、取り込んだあとは各マシンの Codex で `/hooks` を開く。
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

MARK = "#cmux-tui-journal-hook"  # cmux が自分のフックの末尾に付けるマーカー
TARGETS = (("claude", ".claude/settings.json", "claude/settings.json"),
           ("codex", ".codex/hooks.json", "codex/hooks.json"))


def find_cmux_tui(given):
    if given:
        return given
    bundled = os.environ.get("CMUX_BUNDLED_CLI_PATH")  # cmux の端末の中では、同梱の CLI のパスが設定されている
    candidates = [os.path.join(os.path.dirname(bundled), "cmux-tui")] if bundled else []
    candidates += [shutil.which("cmux-tui"), os.path.expanduser("~/.local/bin/cmux-tui")]
    return next((c for c in candidates if c and os.access(c, os.X_OK)), None)


def generate(cmux_tui):
    """空のホームディレクトリに cmux のフックを追加させ、書き込まれた内容を読み込む。手元の設定は変更させない。"""
    with tempfile.TemporaryDirectory() as home:
        # cmux-tui は設定とフックの保存先を指定する環境変数を HOME より優先します。
        env = {key: value for key, value in os.environ.items() if key not in ("CLAUDE_CONFIG_DIR", "CODEX_HOME", "XDG_DATA_HOME")}
        subprocess.run([cmux_tui, "agent", "hook", "install"] + [agent for agent, _, _ in TARGETS],
                       env=dict(env, HOME=home), check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, timeout=60)
        generated = {}
        for agent, written, _ in TARGETS:
            with open(os.path.join(home, written)) as f:
                generated[agent] = json.load(f)["hooks"]
        return generated


def is_cmux(hook):
    return MARK in hook.get("command", "")


def merge(hooks, generated):
    """cmux のフックだけを置き換える。自分で書いたフックとその順番は変えない。"""
    merged = {}
    for event in [*hooks, *sorted(generated.keys() - hooks.keys())]:
        groups = generated.get(event, [])
        kept = []
        for group in hooks.get(event, []):
            # 末尾に追加し直すと、cmux のあとに手書きのフックがあるだけで --check が差分を報告する
            if any(is_cmux(h) for h in group["hooks"]):
                kept.extend(groups)
                groups = []
            rest = [h for h in group["hooks"] if not is_cmux(h)]
            if rest:
                kept.append(dict(group, hooks=rest))
        if kept or groups:
            merged[event] = kept + groups
    return merged


def main():
    parser = argparse.ArgumentParser(description="cmux がエージェントに追加するフックを、このリポジトリの設定に取り込む")
    parser.add_argument("--check", action="store_true", help="書き換えず、取り込み直す必要があれば終了コード 1 で終了する")
    parser.add_argument("--cmux-tui", help="cmux-tui のパス（既定は cmux に同梱のもの）")
    parser.add_argument("--repo", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                        help=argparse.SUPPRESS)
    args = parser.parse_args()

    cmux_tui = find_cmux_tui(args.cmux_tui)
    if not cmux_tui or not os.access(cmux_tui, os.X_OK):
        sys.exit("cmux-tui が見つかりません。cmux の端末の中で実行するか、--cmux-tui でパスを指定してください")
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
            # 使用中の設定（~/.claude/settings.json の実体）なので、途中まで書いた内容を読ませない
            with tempfile.NamedTemporaryFile("w", dir=os.path.dirname(path), delete=False) as f:
                f.write(after)
            shutil.copymode(path, f.name)
            os.replace(f.name, path)

    if not stale:
        print("cmux のフックは最新の状態です")
    elif args.check:
        print("cmux のフックを取り込み直す必要があります: " + "、".join(stale))
        sys.exit(1)
    else:
        print("cmux のフックを取り込みました: " + "、".join(stale))
        print("Codex のフックが変わったら、各マシンの Codex で /hooks を開いて、再度信頼してください")


if __name__ == "__main__":
    main()
