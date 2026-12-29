#!/usr/bin/env python3
"""Antigravity のフックの設定（~/.gemini/config/hooks.json）に、リポジトリのフックの定義を混ぜ込む。

このファイルには、cmux などのほかのツールも、自分の名前の定義を書き込む。リンクにすると、それらが失われる。
リポジトリにある名前の定義だけをリポジトリの内容に合わせ、ほかの名前の定義には触らない。

    merge-hooks.py state <リポジトリの hooks.json> <手元の hooks.json>
        same   リポジトリにある定義は、手元と同じ
        merge  手元に無いか、異なる定義がある
    merge-hooks.py write <リポジトリの hooks.json> <手元の hooks.json>
        リポジトリにある定義を、手元のファイルに書き込む（手元のファイルが無ければ作る）
"""

import json
import os
import sys
import tempfile


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def main():
    action, source, target = sys.argv[1:]
    repo = load(source)
    live = load(target) if os.path.exists(target) and os.path.getsize(target) > 0 else {}
    if not isinstance(live, dict):
        sys.exit(f"フックの設定の形が想定と違います: {target}")
    if action == "state":
        print("same" if all(live.get(name) == hook for name, hook in repo.items()) else "merge")
        return
    live.update(repo)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(target), prefix=".hooks.json.")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(live, f, ensure_ascii=False, indent=2)
        f.write("\n")
    # ほかのツールの定義も入っているので、パーミッションは広げない（新しく作るときは 600）
    if os.path.exists(target):
        os.chmod(tmp, os.stat(target).st_mode & 0o777)
    os.replace(tmp, target)


if __name__ == "__main__":
    main()
