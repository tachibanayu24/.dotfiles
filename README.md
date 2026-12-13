# .dotfiles

tachibanayu24 の個人用の設定ファイル。本人が手で使う環境を、どの Mac でも同じにする。コマンド 1 つで新しい Mac に入る。

## セットアップ

新しい Mac では、次の 1 行で Homebrew の導入からリンクの作成までを行う。

```bash
curl -fsSL https://raw.githubusercontent.com/tachibanayu24/.dotfiles/master/install.sh | bash
```

リポジトリが手元にあるときは、その中の `install.sh` を流す。

```bash
./install.sh             # すべて入れる
./install.sh --headless  # 画面のないマシン向け。GUI アプリとその設定を入れない
./install.sh --no-brew   # Homebrew とパッケージの導入を飛ばす
./install.sh --dry-run   # 何をするかだけ表示する
./install.sh --check     # 何も変えずに、リンクがリポジトリを指しているかを調べる
```

`install.sh` は途中で質問せず、何度流しても同じ結果になる。リンク先に既にファイルやリンクがあるときは、消さずに `~/.dotfiles-backup/<日時>-<乱数>/` へ退避する。失敗したものがあれば最後にまとめて表示し、終了コードを 1 にする。

質問はしないが、人の操作が要る場面はある。Homebrew の導入と一部のアプリ（Karabiner-Elements など）は管理者のパスワードを求める。手で入れたアプリが既にあると、同じアプリの cask は入らず、失敗として表示される。

## 入るもの

| | 通常 | `--headless` |
|---|---|---|
| zsh、Git、Neovim の設定 | 入る | 入る |
| エージェントへの指示（`agents/AGENTS.md`）と Claude Code の設定 | 入る | 入る |
| CLI（`Brewfile`） | 入る | 入る |
| フォント、GUI アプリ、iOS のビルド環境（`Brewfile.desktop`） | 入る | 入らない |
| Ghostty、cmux、Karabiner-Elements、VSCode の設定と拡張 | 入る | 入らない |

`--headless` は入れるものを減らすだけで、既に入っているものは消さない。

## 構成

| 場所 | 中身 |
|---|---|
| `install.sh` | セットアップの入口 |
| `.zshrc`、`.zimrc`、`.tachibanayu24.zsh-theme` | zsh（ZIM Framework）の設定とプロンプト |
| `.gitconfig` | Git の設定とエイリアス |
| `Brewfile`、`Brewfile.desktop` | Homebrew で入れるもの |
| `nvim/` | Neovim の設定（kickstart.nvim が土台） |
| `ghostty/`、`cmux/`、`karabiner/`、`vscode/` | 各アプリの設定 |
| `agents/AGENTS.md` | どのリポジトリでもエージェントに守らせる指示の原本 |
| `claude/` | Claude Code の設定（`settings.json`）、ステータスライン、スマホへの通知 |
| `scripts/test.sh` | 一時ディレクトリを HOME にして `install.sh` を検査する |
| `AGENTS.md`、`CLAUDE.md` | このリポジトリを編集するエージェントへの注意 |

## エージェントへの指示

`agents/AGENTS.md` が原本で、各エージェントが読む場所からリンクする。書き換えるのはこの 1 つだけでよい。

| エージェント | リンクを張る場所 |
|---|---|
| Claude Code | `~/.claude/CLAUDE.md` |
| Codex | `~/.codex/AGENTS.md` |
| Gemini CLI、Antigravity | `~/.gemini/GEMINI.md` |

書き足した内容は、このマシンでは次のセッションから効く。ほかのマシンに届けるには、コミットして push し、そのマシンで pull する。

ツールが保存のときにリンクを実ファイルに置き換えると、書き足した内容がリポジトリに入らなくなる。`./install.sh --check` で見つけられる。

公開されるので、社名や案件の話は書かない。

## Claude Code の設定

`claude/settings.json` を `~/.claude/settings.json` からリンクする。許可するコマンド、言語、モデル、フック、有効にするプラグインが入っている。

Claude Code は、`/config` やモデルの切り替え、プラグインの有効化のときにこのファイルを自分で書き換える。リポジトリに差分が出たら、引き継ぎたい変更だけをコミットする。公開されるので、このマシンだけのパスや非公開のリポジトリの名前が入っていないかを確かめる。保存のときにリンクが実ファイルに置き換わっていないかは `./install.sh --check` で分かる。

フックは [claude-code-remote](https://github.com/tachibanayu24/claude-code-remote) のスクリプト（`~/.claude/hooks/`）を呼ぶ。新しいマシンでは、それを入れるまでフックが失敗する。認証情報の入った `~/.claude/hooks/.env` は、このリポジトリに入れない。

`claude/notify.py` は、長くかかった手番が終わったときと、許可や質問で止まったときに、[ntfy](https://ntfy.sh) でスマホへ通知する。通知をタップすると、Claude アプリでそのセッションが開く。通知の絵は Claude Code のマスコットで、[Dashboard Icons](https://dashboardicons.com/icons/clawd) の URL を ntfy に渡す。送り先のトピックの URL（`https://ntfy.sh/<トピック名>`）を `~/.config/claude-notify/url` に 1 行で書き、スマホの ntfy アプリで同じトピックを購読する。トピック名を知っていれば誰でも読めるので、推測できない名前にして、このリポジトリに入れない。このファイルが無いマシンでは何も送らない。

## 端末

ふだん使う端末は [cmux](https://cmux.com/)。エージェントを並べて見るための端末で、フォント、配色、透過、キーは `ghostty/config` をそのまま読む。見た目を変えるときは `ghostty/config` を直す。

`cmux/cmux.json` には cmux だけの設定を、`cmux/dock.json` には右側に常駐させる端末を書く。ドックには `claude agents`（バックグラウンドで動いているセッションの一覧）を置いてある。`agent-board` というコマンドが入っているマシンでは、代わりにそれを開く。その下には、`agent-usage`（契約ごとの利用枠）が入っていればそれを、無ければ素の端末を置く。利用枠の数字は、Claude Code のステータスライン（`claude/statusline.sh`）が `~/.cache/agent-usage/` に書く。ドックの定義が効くのは初めて開くときだけで、その後は前回の配置が復元される。復元されるのは配置だけなので、`cmux/dock-control` が、開くたびに自分をそのペインの再開コマンドとして cmux に登録する。cmux が再起動のあとにそれを自動で流すには、マシンごとに 1 回、ドックのペインを右クリックして `Resume Commands` → `Edit`（そのまま保存）→ `Review Approval…` → `Auto-Restore` を選ぶ。ボードはマウスを受け取るので、先に `q` で終わらせてから右クリックする。

`cmux/sidebars/fleet.js` は、左のサイドバーを差し替える自作の一覧。上に稼働計（動いているエージェントの数を針で指す）、下にワークスペースをグループごとに並べる。`agent-board` があれば、稼働計と行の点は Claude Code の状態にその判定を使う。リンクを張っただけでは切り替わらないので、使うときは `cmux sidebar select fleet` を実行する。

稼働計の下には、マシンの状態（バッテリー、CPU、メモリ、通信量）を出す。サイドバーは自分では調べられないので、`cmux/sidebar-feed.py` が 5 秒おきに集めて、グループのアンカー（見出しの裏のワークスペース）の説明文に書いて渡す。通信量は OS が数えている送受信バイト数の差分で、計測のための通信はしない。cmux は自分の中で起動したプロセスからの接続しか受けないので、cmux の中で開いたシェル（`.zshrc`）がこの常駐を起こす。同時に動くのは 1 つだけ。

その下の 1 行は、GitHub で自分が手を出すべき量。目のアイコンはレビューを頼まれている PR、矢印は自分が出して開いている PR（CI が落ちているものがあれば赤で数を添える）、丸は、自分に割り当てられた Issue、自分が立てた Issue、自分のリポジトリの Issue（どれも直近 1 年に更新されたもの）。同じ常駐が `gh` で 5 分おきに数える。`gh` が無いマシンや、取れないときは出さない。

Ghostty も入れてある。Ctrl+` のクイックターミナルは cmux に無いので、使うときは Ghostty を起動しておく。

## このマシンだけの設定

Git で管理したくない設定は `~/.zshrc.local` に書く。`.zshrc` が最後に読み込む。ツールのインストーラーが `~/.zshrc` に追記した行は、リポジトリの `.zshrc` に差分として現れるので、残すものは該当の節に整理し、このマシンだけのものは `~/.zshrc.local` に移す。

特定の役割のマシン（常時稼働のサーバーなど）に固有の設定は、このリポジトリには置かない。そのマシンを構成する側が、`--headless` で dotfiles を入れたうえで足す。

## 誤操作の防止

`.zshrc` は、次のコマンドを実行前に止める。エイリアスを展開した後の形で判定し、`&&` や `;` でつないだ後ろのコマンドも対象にする。実行したいときは先頭に `\` を付ける。

- `git push origin main` など、保護したいブランチへの直接の push
- ルートやホームを丸ごと消す `rm -r`
- `code /` や打ち間違いでの VSCode の起動

## 注意

Karabiner-Elements は、アプリから設定を変えるとリンクを実ファイルに置き換える。変更をリポジトリに取り込むには、ファイルをコピーしてからリンクを張り直す。

```bash
cp ~/.config/karabiner/karabiner.json karabiner/karabiner.json
./install.sh --no-brew
```

Neovim のプラグインは初回の起動時に入る。入り終わったら `:checkhealth` で確かめる。

## 検査

```bash
./scripts/test.sh
```

手元の設定には触れない。同じ検査が GitHub Actions でも走る。
