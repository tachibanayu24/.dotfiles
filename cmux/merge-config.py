#!/usr/bin/env python3
"""cmux.json に、cmux がこのマシンで書き込んだ再開コマンドの承認（terminal.resumeCommands）を引き継ぐ。

cmux は承認を記録するとき、リンクを実ファイルに置き換える。承認はマシンごとの設定で、リポジトリには含められない。

    merge-config.py state <リポジトリの cmux.json> <手元の cmux.json>
        link   引き継ぐ承認が無い（リンクしてよい）
        same   承認以外は、リポジトリと同じ
        merge  承認があり、ほかの設定がリポジトリと異なる
    merge-config.py write <リポジトリの cmux.json> <手元の cmux.json>
        リポジトリの設定に手元の承認を追加した内容で、手元のファイルを置き換える
"""

import json
import os
import re
import sys
import tempfile


def load(path):
    """コメントと末尾のカンマを許容する JSON を読み込む。"""
    with open(path, encoding="utf-8") as f:
        text = f.read()
    string = r'"(?:\\.|[^"\\])*"'
    text = re.sub(string + r"|//[^\n]*|/\*.*?\*/", lambda m: m[0] if m[0][0] == '"' else "", text, flags=re.S)
    text = re.sub(string + r"|,(?=\s*[}\]])", lambda m: m[0] if m[0][0] == '"' else "", text, flags=re.S)
    return json.loads(text)


def main():
    action, source, target = sys.argv[1:]
    repo, live = load(source), load(target)
    approvals = live.get("terminal", {}).pop("resumeCommands", None)
    if action == "state":
        print("link" if not approvals else "same" if live == repo else "merge")
        return
    repo.setdefault("terminal", {})["resumeCommands"] = approvals
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(target), prefix=".cmux.json.")  # パーミッションは 600
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(repo, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, target)


if __name__ == "__main__":
    main()
