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
| エージェントへの指示（`agents/AGENTS.md`）と、Claude Code と Codex の設定 | 入る | 入る |
| CLI（`Brewfile`） | 入る | 入る |
| フォント、GUI アプリ、iOS のビルド環境（`Brewfile.desktop`） | 入る | 入らない |
| Ghostty、cmux、Karabiner-Elements、VSCode の設定と拡張 | 入る | 入らない |
| Docker Desktop と、その VM のメモリ | 入る | 入らない |

`--headless` は入れるものを減らすだけで、既に入っているものは消さない。

コンテナは、画面のあるマシンでは Docker Desktop で動かす。VM のメモリは既定だと実メモリが多くても 8 GB なので、`install.sh` が実メモリの半分（上限 16 GiB）にする。

- 入れるのは、まだ決まっていないときだけ。画面や手で決めた値は変えない
- 設定は Docker Desktop を一度起動すると作られる。新しいマシンでは、起動して終了してから `install.sh` を流し直す
- Docker Desktop が動いているあいだは書き換えない（止めるとコンテナも止まるので、自分では止めない）。終了してから流し直す
- 画面のないマシンでは Docker Desktop を使わない（ログインした画面が要るため）。`docker` の CLI だけが入るので、実行環境は別に用意する

## 構成

| 場所 | 中身 |
|---|---|
| `install.sh` | セットアップの入口 |
| `.zshrc`、`.zimrc`、`.tachibanayu24.zsh-theme` | zsh（ZIM Framework）の設定とプロンプト |
| `.gitconfig` | Git の設定とエイリアス。そのマシンだけの設定は `~/.gitconfig.local` に書く（`gh auth login` が `~/.gitconfig` に足した認証ヘルパーは、そちらへ移す） |
| `Brewfile`、`Brewfile.desktop` | Homebrew で入れるもの |
| `nvim/` | Neovim の設定（kickstart.nvim が土台） |
| `ghostty/`、`cmux/`、`karabiner/`、`vscode/` | 各アプリの設定 |
| `cmux/sync-hooks.py` | cmux がエージェントに入れるフックを、`claude/` と `codex/` の設定に取り込む（下の「cmux の SSH の先で、状態と通知を出す」） |
| `macos/defaults.sh` | macOS の操作まわりの設定（下の「macOS の設定」） |
| `agents/` | どのエージェントにも共通のもの。守らせる指示の原本（`AGENTS.md`）と、自作のスキル（`skills/`） |
| `claude/` | Claude Code の設定（`settings.json`）、ステータスライン、フック（`hooks/`） |
| `codex/` | Codex のフック（`hooks.json`） |
| `scripts/test.sh` | 一時ディレクトリを HOME にして `install.sh` を検査する |
| `AGENTS.md`、`CLAUDE.md` | このリポジトリを編集するエージェントへの注意 |

## macOS の設定

キーボード、トラックパッド、Dock、Finder、メニューバー、ショートカットは `macos/defaults.sh` でそろえる。`install.sh` からは呼ばない（画面で変えた値も、書いてある値へ戻すため）。新しい Mac では、`install.sh` のあとに 1 回流す。

```bash
./macos/defaults.sh          # 入れる
./macos/defaults.sh --check  # 何も変えずに、違っている設定を並べる（あれば終了コード 1）
```

- 入れる値は、スクリプトに 1 行ずつ書いてある。画面で変えた設定を残したいときは、スクリプトの値も直す
- Dock、Finder、メニューバーはその場で変わる。言語、キーボード、トラックパッド、ショートカットは、ログインし直すと効く
- リポジトリを持たないユーザーには、`ssh <ユーザー>@<マシン> bash -s < macos/defaults.sh` で流せる
- Spotlight と入力ソースの切り替えのショートカットを切る。代わりに Raycast（Control+Space）と Karabiner-Elements（Command 単体で英数とかな）を使うので、どちらも入っていないマシンでは、入れてから流す
- 入らないもの: Raycast の設定（Raycast の Export と Import で移す）、修飾キーの入れ替え、ジェスチャの個別の設定（既定のまま使っている）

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

`claude/hooks/rm-rewrite.mjs` は、消す場所を実行前に確定できない `rm`（`cd` と同じコマンドにある相対パスの `dir/*`、空かもしれない変数の直下の `$VAR/*`）と、zsh 固有の `${(f)…}` のような展開フラグを拒否し、Claude に書き直させる。Claude Code はこの形に yolo モードでも確認を出すので、それを本人に回さないためのもの。

`claude/hooks/chrome-profile.mjs` は、Claude in Chrome の最初の操作の前に、Chrome のプロファイルを確認させる。セッションごとに、`https://myaccount.google.com/` を開いてログイン中の Google アカウントを読むまで、ほかのページの操作を拒否する（ブラウザを切り替えると、もう一度確認させる）。アカウントが話題に合うかどうかの判断は、エージェントへの指示（`agents/AGENTS.md` の「ブラウザ」）に従って Claude がする。

ほかのフックは [cc-notifier](https://github.com/tachibanayu24/cc-notifier) のスクリプトを呼ぶ。手番の終わりと確認待ちを Android へ通知し、ウィジェットにセッションの状態を出すためのもの。新しいマシンでは、cc-notifier を clone して `~/.claude/hooks/cc-notifier-hook.mjs` から `hooks/cc-notifier-hook.mjs` へ、`~/.local/bin/cc-notify` から `hooks/cc-notify.mjs` へリンクを張り、送り先と共有シークレットを `~/.config/cc-notifier/env` に書く（このリポジトリには入れない）。`cc-notify` は、LLM が本人を呼ぶためのコマンドで、呼ぶ基準は `agents/AGENTS.md` にある。そのファイルが無いマシンでは、フックは何も送らない。

## Codex の設定

`codex/hooks.json` を `~/.codex/hooks.json` からリンクする。Claude Code と同じ cc-notifier のスクリプトを、`codex` を付けて呼ぶ。Codex は信頼していないフックを動かさないので、cmux の外で使うマシンでは、Codex の中で `/hooks` を開いて 1 回信頼する（cmux は、中で起動した Codex のフックを確認なしで動かす）。

## cmux の SSH の先で、状態と通知を出す

`cmux ssh <接続先>` でつないだ先のセッションは、エージェントのフックから状態（実行中、確認待ち、待機）と通知を cmux に届ける。cmux は接続のたびにそのフックを入れようとするが、設定がシンボリックリンクだと「リンクは置き換えない」と拒否して、何も出なくなる。このリポジトリは設定をリンクで配るので、cmux のフックを `claude/settings.json` と `codex/hooks.json` に取り込んである（コマンドの末尾に `#cmux-tui-journal-hook` が付いているもの）。

- cmux の端末の中で起動したエージェントでだけ働き、それ以外では何もしない
- cmux を更新したら `cmux/sync-hooks.py --check` を流し、差分があれば `cmux/sync-hooks.py` で取り込み直す（空のホームに cmux のフックを入れさせて、cmux の分だけを入れ替える）
- Codex はフックが変わると信頼し直しを求める。取り込んだあとは、cmux の外で Codex を使うマシンで `/hooks` を開く
- cmux は、つないだ先の端末の PATH の先頭に `claude` と `codex` の shim も置く。Codex は常駐（app-server）の環境でフックを動かすので、取り込んだフックだけでは届かず、shim が端末の宛先を埋め込んで起動する必要がある。`.zshrc` は PATH を組み直すので、最後に shim を先頭へ戻している
- つないだ先の Claude Code は、そのままでは読んだ画像を端末に出さない。cmux の端末は画像（Kitty graphics）を手元まで通すが、端末名を `libghostty` と名乗り、Claude Code がこれを画像を出せる端末として扱わないため。`.zshrc` が、cmux の端末の中に限って `CLAUDE_CODE_FORCE_TERMINAL_IMAGES=1` を立てている（Claude Code がこの名前に対応したら外す。`claude --debug` の記録の `kittyGraphics=` で判定を見られる）

`~/.codex/config.toml` はリンクしない。Codex 自身が書き換え、このマシンだけのパスや接続先も入るため。`install.sh` が、無い項目だけを足す（手で決めた値は変えない）。1 行目は、`AGENTS.md` の無いリポジトリで、代わりに `CLAUDE.md` を読ませるためのもの。モデル、推論の強さ、話し方は、マシンによって結果が変わらないようにそろえる（無いと、そのマシンの Codex の既定になる）。

```toml
project_doc_fallback_filenames = ["CLAUDE.md"]
model = "gpt-6.3-astra"
model_reasoning_effort = "medium"
personality = "pragmatic"
```

## 自作のスキル

`agents/skills/` に置く。`install.sh` が、スキルごとに `~/.claude/skills/`（Claude Code）と `~/.agents/skills/`（Codex）からリンクする。`local-cleanup` は手元のマシンの掃除で、Docker、Git のブランチと worktree と stash、パッケージマネージャーのキャッシュ、長く触っていないリポジトリの生成物を調べ、選んだものだけを消す。調べる処理と消す処理は `scripts/cleanup.py` にあり、単独でも動く（`cleanup.py scan` は何も消さない）。

## 端末

ふだん使う端末は [cmux](https://cmux.com/)。エージェントを並べて見るための端末で、フォント、配色、透過、キーは `ghostty/config` をそのまま読む。見た目を変えるときは `ghostty/config` を直す。

`cmux/cmux.json` には cmux だけの設定を（cmux が再開コマンドの承認を書き足すと実ファイルに変わるので、`install.sh` は承認を残して、ほかの設定だけをそろえる）、`cmux/dock.json` には右側に常駐させる端末を書く。ドックには `claude agents`（バックグラウンドで動いているセッションの一覧）を置いてある。`agent-board` というコマンドが入っているマシンでは、代わりにそれを開く。その下には、`agent-usage`（契約ごとの利用枠）が入っていればそれを、無ければ素の端末を置く。利用枠の数字は、Claude Code のステータスライン（`claude/statusline.sh`）が `~/.cache/agent-usage/` に書く。ドックの定義が効くのは初めて開くときだけで、その後は前回の配置が復元される。復元されるのは配置だけなので、`cmux/dock-control` が、開くたびに自分をそのペインの再開コマンドとして cmux に登録する。cmux が再起動のあとにそれを自動で流すには、マシンごとに 1 回、ドックのペインを右クリックして `Resume Commands` → `Edit`（そのまま保存）→ `Review Approval…` → `Auto-Restore` を選ぶ。ボードはマウスを受け取るので、先に `q` で終わらせてから右クリックする。

`cmux/cmux.json` のアクションで、`Cmd+0` を COMMAND CENTER のワークスペースに割り当てている（無ければ作り、あればそこへ移る）。COMMAND CENTER は、動いているセッションをタイルで見渡して、そこから指示を送る画面で、`agent-home` というコマンド（サーバー）が出す。入っているマシンでは、cmux の中で開いたシェル（`.zshrc`）がこれを起こす。サイドバーでは一覧に並べず、一覧の上に「0」の行として出す。ほかの行の番号（Cmd+1〜9）がずれないように、サイドバーが COMMAND CENTER を、cmux が番号を振らない位置（最後の行の直前）へ動かす。

`cmux/sidebars/fleet.js` は、左のサイドバーを差し替える自作の一覧。上に稼働計（動いているエージェントの数を針で指す）、下にワークスペースをグループごとに並べる。`agent-board` があれば、稼働計と行の点は Claude Code の状態にその判定を使う（別のマシンにつないだワークスペースは、`agent-board` が知らないので、cmux の渡す状態を使う）。リンクを張っただけでは切り替わらないので、使うときは `cmux sidebar select fleet` を実行する。

稼働計の下には、マシンの状態（バッテリー、CPU、メモリ、通信量）を出す。サイドバーは自分では調べられないので、`cmux/sidebar-feed.py` が 5 秒おきに集めて、グループのアンカー（見出しの裏のワークスペース）の説明文に書いて渡す。通信量は OS が数えている送受信バイト数の差分で、計測のための通信はしない。cmux は自分の中で起動したプロセスからの接続しか受けないので、cmux の中で開いたシェル（`.zshrc`）がこの常駐を起こす。同時に動くのは 1 つだけ。

別のマシンで開発するときの接続先（`REMOTE_DEV_HOST`、下の「別のマシンで開発する」）を決めてあると、その下に接続先の状態を区切って出す（見分けられるように、どちらの区画にもマシンの名前の見出しを付け、計器の並びをそろえる。バッテリーの場所がディスクになる）。動いているエージェントの数（`agent-board` があれば）、コンテナの数、CPU、メモリ、ディスク、通信量で、つながらないあいだは `OFFLINE` になる。接続先には何も置かない。`cmux/sidebar-feed.py` が 15 秒おきに、自分自身を SSH 越しに接続先の `python3` へ流して、結果を受け取る（接続は使い回す。パスワードを聞かれる接続先では、何も出ない）。

ワークスペースの行の 3 行目には、そのワークスペースの負荷（CPU とメモリ）を出す。端末のプロセスとその子孫を足したもので、CPU は 200% から黄、400% から赤、メモリは 4GB から黄、8GB から赤にする。メモリは RSS の合計なので、共有している分は重ねて数える。親から切り離されて常駐したプロセスと、コンテナの中のプロセスは入らない。

別のマシンにつないだワークスペース（`cmux ssh`）は、プロセスが手元に無いので、3 行目には負荷の代わりに接続先の名前を出す（切れていれば赤）。cmux はこの種類のワークスペースのブランチを渡さないので、2 行目のブランチは、上の常駐が接続先に聞いた値で補う（`REMOTE_DEV_HOST` につないだものだけ）。

ワークスペースの行に出すポートからは、エージェント自身が内部用に開いているもの（Claude Code がセッションごとに 1 つ開く）を除く。開発用のサーバーではないので、出しても開く先が無い。どのポートがそうかは、フィードが待ち受けの持ち主を調べて渡す。

ワークスペースの一覧の下には、Docker の使用状況を出す。上に全体（動いているコンテナの数、VM に割り当てたメモリに対する使用量、CPU、ディスクの使用量とそのうち消せる量）、その下に compose のプロジェクトごとの内訳を、メモリの多い順に全部並べる。`docker stats` は 1 回に数秒かかるので、別のスレッドで 30 秒おきに取る。Docker が動いていなければ出さない。

その下の 1 行は、GitHub で自分が手を出すべき量。目のアイコンはレビューを頼まれている PR、矢印は自分が出して開いている PR（CI が落ちているものがあれば赤で数を添える）、丸は、自分に割り当てられた Issue、自分が立てた Issue、自分のリポジトリの Issue（どれも直近 1 年に更新されたもの）。同じ常駐が `gh` で 5 分おきに数える。`gh` が無いマシンや、取れないときは出さない。

Ghostty も入れてある。Ctrl+` のクイックターミナルは cmux に無いので、使うときは Ghostty を起動しておく。

## 別のマシンで開発する

開発の処理を常時稼働のマシンで動かし、手元は cmux で見て指示するだけにするときの入口。接続先の名前はこのリポジトリに書かず、手元の `~/.ssh/config` に `Host` を書いて、その名前を `~/.zshrc.local` に置く。

```sh
export REMOTE_DEV_HOST=<エージェントを動かすユーザーの Host>
export REMOTE_SCREEN_HOST=<画面にログインするユーザーの Host>   # 同じなら要らない
```

| コマンド | すること |
| --- | --- |
| `rshell [ディレクトリ]` | 接続先の同じ場所を、cmux のワークスペース（`cmux ssh`）で開く。既定は今いる場所。2 台は、ホームの下を同じ配置にしておく |
| `rscreen [Host]` | 接続先の画面共有を開く |
| `rclaude [claude の引数]` | 接続先の、今いるのと同じ場所をワークスペースで開き、そこで Claude Code を起こす。`rclaude --continue` は直近のセッションの続き、`rclaude --resume` は選んで再開、引数なしは新しいセッション |
| `rclaude-yolo [claude の引数]` | `rclaude` と同じだが、権限確認を飛ばして起こす（手元の `claude-yolo` にあたる） |
| `rtidy [-n]` | 接続先の cmux に残った、使われていない端末とワークスペースを閉じる（`-n` は一覧だけ）。`rshell`、`rclaude`、`rrestore` は、開く前にこれを流す |
| `rrestore [-n]` | 接続先が再起動したあとに、そのとき動いていた Claude Code のセッションを、まとめて開き直す（`-n` は一覧だけ） |

`rshell` で開いた端末で起動したエージェントは、サイドバーに状態が出て、終わると通知が届く（上の「cmux の SSH の先で、状態と通知を出す」）。ワークスペースを閉じても、手元のマシンを閉じても、接続先のプロセスは残る。同じ端末で、終了したセッションを `claude --continue` や `--resume` で再開すると、状態が出なくなる（cmux が、終了済みのセッションのイベントとして捨てる）。再開は新しい端末でする。

接続先が再起動すると、端末とセッションのプロセスは消える（会話の履歴は残る）。どの場所でどのセッションが動いていたかは、接続先の `agent-sessions`（`remote/agent-sessions`）が、Claude Code のフック（開始、応答の終わり、終了）のたびに書き留めている（`~/.local/state/agent-sessions/<起動した時刻>.json`。端末で開いた対話のセッションだけ）。`rrestore` はそれを読み、前の起動で動いていて今は動いていないセッションを、1 つずつ `claude --resume` で開き直す。実行中だった応答と処理は戻らない。開き直すときは、ワークスペースのシェルに `claude --resume` を打ち込む（`cmux ssh --command` で直接起こした Claude Code は、終了すると端末ごと止められ、ワークスペースが閉じる）。Codex のセッションは、まだ対象にしていない。

手元でワークスペースを閉じても、接続先の cmux には端末とワークスペースが残ってたまる。接続先の `remote-tidy`（`remote/tidy`）が、閉じてよいものだけを選んで閉じる。閉じるのは、終了した端末、どの画面にも出ていなくて（クライアントが付いていない）シェルが入力を待っているだけの端末、端末が残らないワークスペース。何かが動いている端末（エージェント、ジョブ）は、画面に出ていなくても閉じない。手で選んで閉じない（題名で見分けようとして、動いているセッションを止めたことがある）。

つながれた側の zsh は、今いる場所を端末に知らせる（`.zshrc`）。cmux はそれをワークスペースの場所として出す。

接続先のエージェントは、手元のファイルを読めない。「最新のスクショ」や「Downloads のこれ」が通じるように、`remote/mirror.py` が手元の `~/Pictures/Screenshots` と `~/Downloads` を、接続先の同じ場所へ写し続ける（`REMOTE_DEV_HOST` があるとき。端末のシェルが起こす）。一方向で、手元のファイルは読むだけ。接続先で作られたファイルには触らない（接続先のエージェントが落としたものは、接続先にだけ残る）。手元で消したファイルは、手元から送ったままのものに限って接続先でも消す（送ったものは、大きさと時刻を添えて `~/.cache/remote-mirror/<接続先>/` に覚えておく。接続先で同じ名前のまま作り直されたもの、書き換えられたものは消さない）。同じ名前のファイルが両方にあれば、手元のもので上書きする。直下の変更は数秒で届き、奥の変更は 5 分おきに拾う。

逆に、接続先のファイルは手元の `open` では開けない。接続先のエージェントは `show <ファイル>` を使う（`remote/show`。手元では `open` と同じ）。接続先では、そのファイルを接続先の中だけ（`127.0.0.1`、URL に合言葉、30 分読まれなければ終了）に HTTP で出して、開いてほしい URL を書き留める。手元の常駐（`show --listen`、cmux の端末のシェルが起こす）がそれを SSH 越しに読み、その接続先につないでいるワークスペースの cmux のブラウザで開く。ファイルは写さない。前に `show` で開いたブラウザがそのワークスペースにあれば、分割を増やさずに、そこへ出す。画像は、Claude Code が読めば端末にも出る（上の「cmux の SSH の先で、状態と通知を出す」）。接続先の cmux のプログラムからブラウザのタブを作る方法（`cmux-tui tab create browser`）は、cmux 0.65.2 ではタブが作り直され続けて中身が出なかったので使っていない。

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
