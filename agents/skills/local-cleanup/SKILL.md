---
name: local-cleanup
description: 手元のマシンの掃除（Docker、Git のブランチと worktree と stash、パッケージマネージャーのキャッシュ、長く触っていないリポジトリの生成物）。本人が掃除したいと明示的に言ったときだけ使い、起動する前に、このスキルで掃除を始めてよいかを本人に確認する。空き容量を聞かれただけのときや、特定のファイルを消すよう頼まれただけのときは使わない。
---

# 手元のマシンの掃除

調べる、選んでもらう、消す、の順に進める。消すのは `scripts/cleanup.py` だけで、本人が番号で選んだ項目に限る。

```sh
python3 ~/.agents/skills/local-cleanup/scripts/cleanup.py scan
python3 ~/.agents/skills/local-cleanup/scripts/cleanup.py apply a1 a2
python3 ~/.agents/skills/local-cleanup/scripts/cleanup.py apply --confirmed c3
```

## 手順

1. 本人が `/local-cleanup`（Codex では `$local-cleanup`）と打って始めたのでなければ、掃除を始めてよいかを先に確認する。調べるだけなら何も消えないことも伝える
2. `scan` を流す。数分かかるので、タイムアウトを 10 分にする。調べる場所を本人が指定したら `--root` で渡す（既定は `~/Workspace`）
3. 出力を本人に見せる。番号、サイズ、対象はそのまま載せ、件数が多い種類は上位と合計にまとめてよい。「調べなかったもの」も省かない
4. 消す番号を本人に選んでもらう。`a`（そのまま消せる）は「a 全部」のようなまとめた指定でよい。`c`（確認が要る）は、何が失われるかを項目ごとに伝えたうえで、本人が番号を挙げたものだけを対象にする
5. `a` は `apply`、`c` は `apply --confirmed` で渡す。`×` が付いた項目は、条件が変わったので残したもの。理由をそのまま伝える
6. 最後に、消したもの、残したもの、空き容量の変化を報告する

## 守ること

- `cleanup.py` を通さずに、`rm`、`docker ... prune`、`git branch -D`、`git worktree remove --force`、`git stash drop` などを自分で流さない。スクリプトが残したものを、別の手段で消さない
- 本人が選んでいない番号を渡さない。「全部」と言われても、`c` は番号で確かめる
- 計画は 30 分で切れる。切れたら `scan` からやり直し、一覧を見せ直す
- 一覧に無いものを消したいと言われたら、このスキルの対象外だと伝え、別の依頼として扱う

## 何が消えるか

`a` は、消しても作り直せるもの。

- マージ済みのブランチ（`git branch -d`。git が未マージと判断したら消えない）
- 実体が無い worktree の登録
- 30 日以上触っていないリポジトリの `node_modules`、`.next`、`dist`、`target`、`.venv`、`.turbo`（Git が無視していて、追跡されたファイルを含まないものだけ）
- Docker の dangling image、build cache、使われていない network
- Homebrew、npm、pnpm、uv、pip のキャッシュ。サイズに `≤` が付くものは全体の大きさで、実際に消えるのは使われていない分

`c` は、戻せないか、入れ直しが要るもの。

- 止まっているコンテナ（volume に置いていないデータも消える）と、どのコンテナも使っていない volume（中のデータは戻せない）
- どのコンテナも使っていないイメージ（次に使うときに pull か build が要る）
- squash merge されたブランチ（PR がマージ済みで、先頭のコミットが同じものだけ。`git branch -D` で消す）
- マージ済みで未コミットの変更が無い worktree（`.env` など、Git が無視しているファイルも一緒に消える。一覧に出る）
- 30 日より古い stash
- Homebrew の、依存として入って今は不要になった formula

稼働中のコンテナ、未コミットの変更がある worktree、プロセスが動いているリポジトリ、マージを確かめられないブランチには触らない。
