# .dotfiles

tachibanayu24 の個人用の設定ファイル。本人が直接操作する環境を、どの Mac でも同じ構成にする。コマンド 1 つで新しい Mac に適用できる。

## セットアップ

新しい Mac では、次の 1 行で Homebrew のインストールからリンクの作成まで完了する。

```bash
curl -fsSL https://raw.githubusercontent.com/tachibanayu24/.dotfiles/master/install.sh | bash
```

リポジトリが手元にあるときは、その中の `install.sh` を実行する。

```bash
./install.sh             # すべてインストールする
./install.sh --headless  # 画面のないマシン向け。GUI アプリとその設定をインストールしない
./install.sh --no-brew   # Homebrew とパッケージのインストールをスキップする
./install.sh --dry-run   # 実行内容を表示するだけで、何も変更しない
./install.sh --check     # 何も変更せずに、リンクと設定と cmux-tui のフィルターを確認する
```

`install.sh` は途中で質問せず、何度実行しても同じ結果になる。リンクの作成先に既にファイルやリンクがあるときは、削除せずに `~/.dotfiles-backup/<日時>-<乱数>/` へ退避する。失敗した処理があれば最後にまとめて表示し、終了コード 1 で終了する。

質問はしないが、人の操作が必要な場面はある。Homebrew と一部のアプリ（Karabiner-Elements など）のインストールでは、管理者のパスワードを求められる。手動でインストールしたアプリが既にあると、同じアプリの cask はインストールされず、失敗として表示される。

## インストールされるもの

| | 通常 | `--headless` |
|---|---|---|
| zsh、Git、Neovim の設定 | ✓ | ✓ |
| エージェントへの指示（`agents/AGENTS.md`）と、Claude Code と Codex の設定 | ✓ | ✓ |
| CLI（`Brewfile`） | ✓ | ✓ |
| フォント、GUI アプリ、iOS のビルド環境（`Brewfile.desktop`） | ✓ | - |
| Ghostty、cmux、Karabiner-Elements、VSCode の設定と拡張 | ✓ | - |
| Docker Desktop とその VM のメモリの設定 | ✓ | - |

`--headless` はインストールする対象を減らすだけで、既にインストールされているものは削除しない。

画面のあるマシンでは、コンテナを Docker Desktop で実行する。VM のメモリの既定値は、実メモリが多くても 8 GB なので、`install.sh` が実メモリの半分（上限 16 GiB）に設定する。

- 設定するのは、値が未設定のときだけ。Docker Desktop の画面や手動で設定した値は変更しない
- 設定ファイルは Docker Desktop を一度起動すると作成される。新しいマシンでは、Docker Desktop を起動して終了してから `install.sh` を再実行する
- Docker Desktop の起動中は設定を書き換えない（終了するとコンテナも停止するため、`install.sh` は Docker Desktop を終了させない）。Docker Desktop を終了してから再実行する
- 画面のないマシンでは Docker Desktop を使わない（GUI へのログインが必要なため）。`docker` の CLI だけがインストールされるので、コンテナの実行環境は別に用意する

## 構成

| 場所 | 内容 |
|---|---|
| `install.sh` | セットアップのエントリーポイント |
| `.zshrc`、`.zimrc`、`.tachibanayu24.zsh-theme` | zsh（ZIM Framework）の設定とプロンプト |
| `.gitconfig` | Git の設定とエイリアス。マシン固有の設定は `~/.gitconfig.local` に書く（`gh auth login` が `~/.gitconfig` に追加した認証ヘルパーは、`~/.gitconfig.local` へ移す） |
| `Brewfile`、`Brewfile.desktop` | Homebrew でインストールするパッケージ |
| `nvim/` | Neovim の設定（kickstart.nvim がベース） |
| `ghostty/`、`cmux/`、`karabiner/`、`vscode/` | 各アプリの設定 |
| `cmux/sync-hooks.py` | cmux がエージェントに追加するフックを `claude/` と `codex/` の設定に取り込む（下の「cmux の SSH 接続先で状態と通知を表示する」） |
| `macos/defaults.sh` | macOS の操作に関する設定（下の「macOS の設定」） |
| `agents/` | すべてのエージェントに共通の設定。エージェントへの指示の原本（`AGENTS.md`）と自作のスキル（`skills/`） |
| `claude/` | Claude Code の設定（`settings.json`）、ステータスライン、フック（`hooks/`） |
| `codex/` | Codex のフック（`hooks.json`） |
| `scripts/test.sh` | 一時ディレクトリを HOME にして `install.sh` をテストする |
| `AGENTS.md`、`CLAUDE.md` | このリポジトリを編集するエージェント向けの注意事項 |

## macOS の設定

キーボード、トラックパッド、Dock、Finder、メニューバー、ショートカットの設定は `macos/defaults.sh` で統一する。システム設定の画面で変更した値もスクリプトの値に戻すため、`install.sh` からは呼び出さない。新しい Mac では、`install.sh` のあとに 1 回実行する。

```bash
./macos/defaults.sh          # 設定を適用する
./macos/defaults.sh --check  # 何も変更せずに、スクリプトの値と異なる設定を一覧表示する（あれば終了コード 1）
```

- 適用する値は、スクリプトに 1 行ずつ書いてある。画面で変更した設定を残したいときは、スクリプトの値も変更する
- Dock、Finder、メニューバーの設定はすぐに反映される。言語、キーボード、トラックパッド、ショートカットの設定は、再ログイン後に反映される
- リポジトリを持たないユーザーには、`ssh <ユーザー>@<マシン> bash -s < macos/defaults.sh` で適用できる
- Spotlight と入力ソースの切り替えのショートカットを無効にする。代わりに Raycast（Control+Space）と Karabiner-Elements（Command 単体で英数とかな）を使うので、この 2 つが無いマシンでは、先にインストールしてから実行する
- 対象外の設定: Raycast の設定（Raycast の Export と Import で移行する）、修飾キーの入れ替え、ジェスチャの個別の設定（既定値のまま使っている）

## エージェントへの指示

`agents/AGENTS.md` が原本で、各エージェントが読み込む場所からリンクする。編集するのはこのファイルだけでよい。

| エージェント | リンクを作成する場所 |
|---|---|
| Claude Code | `~/.claude/CLAUDE.md` |
| Codex | `~/.codex/AGENTS.md` |
| Gemini CLI、Antigravity | `~/.gemini/GEMINI.md` |

追記した内容は、このマシンでは次のセッションから反映される。ほかのマシンに反映するには、コミットして push し、そのマシンで pull する。

ツールがファイルの保存時にリンクを実ファイルに置き換えると、追記した内容がリポジトリに反映されなくなる。この状態は `./install.sh --check` で検出できる。

このリポジトリは公開されているので、社名や案件の話は書かない。

## Claude Code の設定

`claude/settings.json` を `~/.claude/settings.json` からリンクする。許可するコマンド、言語、モデル、フック、有効にするプラグインを設定している。

Claude Code は、`/config` での変更、モデルの切り替え、プラグインの有効化のときに、このファイルを書き換える。リポジトリに差分が出たら、引き継ぎたい変更だけをコミットする。公開されるので、マシン固有のパスや非公開のリポジトリの名前が含まれていないことを確認する。保存時にリンクが実ファイルに置き換わっていないかは `./install.sh --check` で確認できる。

`claude/hooks/rm-rewrite.mjs` は、削除対象を実行前に確定できない `rm`（`cd` と同じコマンドにある相対パスの `dir/*`、空かもしれない変数の直下の `$VAR/*`）と、zsh 固有の `${(f)…}` のような展開フラグを拒否し、Claude に書き直させる。Claude Code はこれらの書き方に対して yolo モードでも確認を求めるので、その確認が本人に届かないようにする。

`claude/hooks/command-guard.mjs` は、戻せない操作のうち、対象が広いか、対象を実行前に確定できない書き方を拒否し、エージェントに書き直させる（Claude Code と Codex の両方に登録している）。`.zshrc` の `preexec` のガードは対話のシェルにしか効かないので、エージェントにはこのフックで同じ役割を持たせる。

| 対象 | 拒否する書き方 | 許可する書き方 |
|---|---|---|
| プロセスの停止 | `pkill`、`killall`、`\| xargs kill`、`kill $(…)`、PID が 0 か負の数の `kill` | PID を確かめたあとの `kill <PID>` |
| Git | 本体の作業ツリーでの `reset --hard`、`clean -f`、`checkout -- `、`restore`、`stash drop`。場所を問わず `stash clear` | linked worktree の中での同じ操作 |
| Docker | `volume prune`、`system prune`、本体の作業ツリーでの `compose down -v` | `volume rm <名前>`、linked worktree の中での `compose down -v` |
| 端末 | `cmux close-window`、`cmux close-workspace` を 1 回のコマンドで複数、`workspace-group delete --close-workspaces`、`tmux kill-server` | `cmux close-workspace` を 1 つ |
| DB | `dropdb`、`DROP DATABASE` | |
| マシン | `shutdown`、`reboot`、`pmset sleepnow`、`launchctl bootout`、`osascript` でのアプリの終了 | |
| `rsync --delete` | dry-run の無いもの | `--dry-run` を付けたもの、確かめたあとの `RSYNC_DELETE_CHECKED=1 rsync …` |

`sudo`、`env`、`timeout`、`xargs`、`bash -c`、`ssh`、`eval`、`trap` を経由する形も判定する。macOS の `pkill` はパターンより後ろのオプションを解釈しないので、`pkill -f x -u $USER` はユーザー名を含むプロセスをすべて停止する。フックが読むのは Bash に渡すコマンドの文字列だけで、スクリプトの中やヒアドキュメントの本文から呼ぶコマンドは拒否できない。拒否された操作が必要なときは、本人が入力欄で `!` を付けて実行する。

`claude/hooks/chrome-profile.mjs` は、Claude in Chrome の最初の操作の前に、Chrome のプロファイルを確認させる。セッションごとに、タブを指定して `https://myaccount.google.com/` を開き、同じタブでログイン中の Google アカウントを読むまで、ほかのページの操作を拒否する（ブラウザを切り替えたときと、確認から 12 時間たったときは、もう一度確認させる。`browser_batch` の中でのブラウザの切り替えは拒否する）。フックを実行できないとき（`node` が無いなど）は、Claude in Chrome の操作を止める。アカウントが話題に合うかどうかの判断は、エージェントへの指示（`agents/AGENTS.md` の「ブラウザ」）に従って Claude がする。

接続されている Chrome は、複数のマシンとプロファイルにまたがり、一覧の名前（Browser 1 など）では区別できない。フックは、このマシンの Chrome の対応表（deviceId と Google アカウント。`~/.config/claude/chrome-browsers.json`。マシンごとのファイルで、リポジトリには入れない）を、拒否するときの理由に添えて、選ぶ先を示す。対応表に無いブラウザは、別のマシンの Chrome かもしれないので、アカウントを読んだあとも、このマシンのサーバー（`localhost`）以外の操作を拒否する。エージェントは、このマシンで起動したサーバーのページをそのブラウザで読めることを確かめてから、`node ~/.claude/hooks/chrome-profile.mjs set <deviceId> <アカウント>` で登録する（手順は拒否の理由に出る。`list` で一覧、`forget <deviceId>` で削除）。本人が Chrome の画面で選んだブラウザ（`switch_browser`）には、対応表を求めない。ブラウザの切り替えは、成功したあとに呼ばれる PostToolUse で確定し、確定するまでは対応表に無いブラウザと同じに扱う。使うブラウザが分からないとき（選んでおらず、最後に選ばれたブラウザの記録も無い）も同じに扱う。拡張を再インストールすると deviceId が変わることがあり、そのときは新しい deviceId を登録し直す。

ほかのフックは [agent-notifier](https://github.com/tachibanayu24/agent-notifier) のスクリプトを呼び出す。ターンの終了と確認待ちを Android へ通知し、ウィジェットにセッションの状態を表示する。新しいマシンでは、agent-notifier を clone して `~/.claude/hooks/agent-notifier-hook.mjs` から `hooks/agent-notifier-hook.mjs` へ、`~/.local/bin/agent-notify` から `hooks/agent-notify.mjs` へリンクを作成し、送信先と共有シークレットを `~/.config/agent-notifier/env` に書く（このリポジトリには含めない）。`agent-notify` は LLM が本人を呼び出す（`help`）か、本人に知らせる（`note`）ためのコマンドで、使う基準は `agents/AGENTS.md` にある。`~/.config/agent-notifier/env` が無いマシンでは、フックは何も送信しない。

## Codex の設定

`codex/hooks.json` を `~/.codex/hooks.json` からリンクする。Claude Code と同じ agent-notifier のスクリプトを、引数 `codex` を付けて呼び出す。Codex は信頼していないフックを実行しないので、cmux の外で使うマシンでは、Codex の中で `/hooks` を開いて 1 回信頼する（cmux は、cmux の中で起動した Codex のフックを確認なしで実行する）。

## Antigravity の設定

`antigravity/hooks.json` のフックの定義を、`~/.gemini/config/hooks.json` に混ぜ込む（`antigravity/merge-hooks.py`）。このファイルには cmux も自分の定義を書き込むので、リンクにはせず、リポジトリにある名前の定義だけを合わせる。agent-notifier のスクリプトを、引数 `agy` を付けて呼び出す。

## cmux の SSH 接続先で状態と通知を表示する

`cmux ssh <接続先>` で接続した先のセッションは、エージェントのフックから状態（実行中、確認待ち、待機）と通知を cmux に送る。cmux は接続のたびにそのフックを追加しようとするが、設定がシンボリックリンクだと「リンクは置き換えない」と拒否し、状態も通知も表示されなくなる。このリポジトリは設定をリンクで配布するので、cmux のフックを `claude/settings.json` と `codex/hooks.json` に取り込んである（コマンドの末尾に `#cmux-tui-journal-hook` が付いているフック）。

- cmux の端末の中で起動したエージェントでだけ動作し、それ以外では何もしない
- cmux を更新したら `cmux/sync-hooks.py --check` を実行し、差分があれば `cmux/sync-hooks.py` で取り込み直す（空のホームディレクトリに cmux のフックを追加させ、cmux のフックだけを置き換える）
- Codex はフックが変わると、再度信頼するよう求める。取り込んだあとは、cmux の外で Codex を使うマシンで `/hooks` を開く
- cmux は、接続先の端末の PATH の先頭に `claude` と `codex` の shim も追加する。Codex は常駐プロセス（app-server）の環境でフックを実行するので、取り込んだフックだけでは状態と通知が届かず、shim が端末の宛先を埋め込んで Codex を起動する必要がある。`.zshrc` は PATH を組み立て直すので、最後に shim を先頭へ戻している
- 接続先の Claude Code は、既定では読み込んだ画像を端末に表示しない。cmux の端末は画像（Kitty graphics）を手元まで転送するが、端末名を `libghostty` と名乗り、Claude Code がこれを画像に対応した端末として扱わないため。`.zshrc` が、cmux の端末の中に限って `CLAUDE_CODE_FORCE_TERMINAL_IMAGES=1` を設定している（Claude Code がこの端末名に対応したら削除する。判定の結果は `claude --debug` のログの `kittyGraphics=` で確認できる）

### 接続先の完了通知とエラー通知

接続先で cmux-tui のフックをインストールしたあとに `./install.sh --no-brew` を実行します。画面のないマシンでは `--headless` も付けます。フックが未インストールならフィルターの配置はスキップします。

cmux-tui 0.1.0 は Claude Code の起動時にも `--settings` でフックを追加します。どちらの設定も同じ `CMUX_TUI_HOOK` を呼びます。接続先の通知には手元の cmux の `notifications.hooks` が適用されないため、デーモンに届く前にこの共通のスクリプトでイベントを選別します。

- `install.sh` は元のスクリプトを同じ場所に `cmux-tui-hook.real` として保存し、`cmux/cmux-tui-hook` を `CMUX_TUI_HOOK` の場所にコピーします。既定は `${XDG_DATA_HOME:-$HOME/.local/share}/cmux-tui/bin/cmux-tui-hook` です
- cmux-tui の更新やフックの再インストール後は `./install.sh --check` で確認します。フィルターが上書きされていたら `./install.sh --no-brew` を再実行します。以前の `.real` は `~/.dotfiles-backup` に退避し、新しい原本を `.real` に保存します。フィルターだけが残って原本がない場合は先に cmux-tui のフックを再インストールします
- `cmux/sync-hooks.py` はエージェントの設定に cmux-tui が生成したフックをそのまま取り込みます。フィルターの配置は `install.sh` が担当します

フィルターは `PostToolUseFailure` を破棄し、`Stop` のときだけ Node.js で `claude/hooks/cmux-stop.mjs` を実行します。`StopFailure` を含むほかのイベントは元のスクリプトにそのまま渡します。

サブエージェント自身の `Stop` と、次の作業が残る間の本体の `Stop` は渡さず、状態を `working` に保ちます。終了しないことがあるバックグラウンドのシェルは待ちません。本体が再開しなければ完了通知は届きません。

- Claude Code では `background_tasks` のうち `running` の `subagent` と `workflow` を数えます。未完了の子の最新の記録が 15 分を超えて更新されていなければ `Stop` を渡します。更新時刻が不明な場合は実行中とみなします
- Codex では `$CODEX_HOME`（既定は `~/.codex`）の `state_*.sqlite` から子の会話記録の場所を取得します。直近の手番が完了も中断もしていない子を数え、15 分を超えて更新がない記録は除外します

最後の `Stop` では引数のイベント名と入力の `hook_event_name` だけを `SessionStart` に変更して元のスクリプトに渡します。Claude Code ではデーモンが完了通知を作らずに状態を `idle` に戻します。**Codex でも `idle` に戻るかは実機で未確認です。** 代わりに渡すイベントは `cmux-stop.mjs` の `IDLE_EVENT` で指定します。

その後に `cmux-tui notification create` で `CMUX_TUI_TERMINAL_ID` の端末へ通知します。接続先は `CMUX_TUI_SOCKET` で指定し、未設定ならセッション名 `cmux` を使います。

- 題は「Claude Code」か「Codex」です。`cwd` があればサブタイトルは「Completed in <ディレクトリ名>」です
- 本文は `last_assistant_message` の冒頭を UTF-8 で 1 KiB まで使います。空なら `transcript_path` の会話記録の末尾から最後の返信を探します。取得できなければ本文は空になります
- 直前に送信した通知と入力のハッシュと送信時刻を `~/.cache/cmux-tui-last-stop` に記録し、5 秒以内の重複送信を省きます。同時に送信した場合はデーモンが同じ文面の通知をまとめます

端末 ID や実行ファイルがない場合、判定や状態更新に失敗した場合、通知コマンドが失敗した場合は元の `Stop` を入力ごと渡します。この場合はデーモンが本文なしの完了通知を作ります。

## Codex の既定値

`~/.codex/config.toml` はリンクしない。Codex 自身が書き換え、マシン固有のパスや接続先も含まれるため。`install.sh` が、不足している項目だけを追加する（手動で設定した値は変更しない）。1 行目は、`AGENTS.md` の無いリポジトリで代わりに `CLAUDE.md` を読み込ませる設定。モデル、推論の強さ、話し方は、マシンによって結果が変わらないように統一する（未設定だと、そのマシンの Codex の既定値になる）。

```toml
project_doc_fallback_filenames = ["CLAUDE.md"]
model = "gpt-6.3-astra"
model_reasoning_effort = "medium"
personality = "pragmatic"
```

## 自作のスキル

`agents/skills/` に配置する。`install.sh` が、スキルごとに `~/.claude/skills/`（Claude Code）と `~/.agents/skills/`（Codex）からリンクする。

- `local-cleanup` は手元のマシンを掃除するスキルで、Docker、Git のブランチと worktree と stash、パッケージマネージャーのキャッシュ、長く更新していないリポジトリの生成物を調べ、選んだものだけを削除する。調査と削除の処理は `scripts/cleanup.py` にあり、単独でも実行できる（`cleanup.py scan` は何も削除しない）。
- `pcloud` は、「pCloud に送って」と頼まれたファイルを、本人の pCloud のアプリ専用のフォルダに送るスキル。トークンと API のホストは `~/.config/pcloud/env` に置く（リポジトリには含めない）

## 端末

ふだん使う端末は [cmux](https://cmux.com/)。複数のエージェントを並べて確認するための端末で、フォント、配色、透過、キーバインドは `ghostty/config` をそのまま読み込む。見た目を変えるときは `ghostty/config` を編集する。

`cmux/cmux.json` には cmux 固有の設定を書く（cmux が再開コマンドの承認を書き込むと実ファイルに変わるので、`install.sh` は承認を残し、ほかの設定だけをリポジトリに合わせる）。`cmux/dock.json` には、右側のドックに常時表示する端末を書く。ドックには `claude agents`（バックグラウンドで実行中のセッションの一覧）を配置している。`agent-board` というコマンドがインストールされているマシンでは、代わりに `agent-board` を開く。その下には、`agent-usage`（契約ごとの利用枠）がインストールされていれば `agent-usage` を、無ければ通常のシェルを開く。利用枠の数値は、Claude Code のステータスライン（`claude/statusline.sh`）が `~/.cache/agent-usage/` に書き込む。ドックの定義が使われるのは初めて開くときだけで、その後は前回の配置が復元される。復元されるのは配置だけなので、`cmux/dock-control` が、起動のたびに自分自身をそのペインの再開コマンドとして cmux に登録する。再起動のあとに cmux が再開コマンドを自動で実行するには、マシンごとに 1 回、ドックのペインを右クリックして `Resume Commands` → `Edit`（そのまま保存）→ `Review Approval…` → `Auto-Restore` を選ぶ。`agent-board` はマウス操作を受け取るので、先に `q` で終了してから右クリックする。

`cmux/sidebars/fleet.js` は、左のサイドバーを置き換える自作の一覧。上に稼働計（実行中のエージェントの数を針で示すメーター）、下にワークスペースをグループごとに表示する。`agent-board` があれば、稼働計と行の点には Claude Code と判定できた Codex のペインで `agent-board --states` の結果を使う。手元の取得に失敗したら最後の成功から 30 秒未満はその結果を使い、以降は cmux の状態に戻す。600 秒を超えて更新が無い Codex を除くのは cmux の状態を使うときだけ。稼働時間はセッション全体で稼働中または停止中の状態が続いた時間を示す。リンクを作成しただけでは切り替わらないので、使うときは `cmux sidebar select fleet` を実行する。

手元と接続先のどちらも、稼働計はセッション数を、グループの見出しはワークスペース数を示します。同じワークスペースに返事待ちと実行中のセッションがある場合、見出しでは返事待ち（◆）と実行中（▸）に 1 件ずつ数えます。行の表示は返事待ちを優先します。

稼働計の下には、マシンの状態（バッテリー、CPU、メモリ、GPU、ディスク、通信量）を表示する。サイドバー自身はマシンの状態を取得できないので、`cmux/sidebar-feed.py` が 5 秒おきに収集し、グループのアンカー（見出しに対応する、行としては表示されないワークスペース）の説明文に書き込んで渡す。通信量は OS が記録している送受信バイト数の差分で、計測のための通信はしない。cmux は cmux の中で起動したプロセスからの接続しか受け付けないので、cmux の中で開いたシェル（`.zshrc`）がこの常駐プロセスを起動する。同時に動作するのは 1 つだけ。値の集計で想定外のエラーが起きると、`~/.cache/cmux-sidebar-feed.log` に記録する。

別のマシンで開発するときの接続先（`REMOTE_DEV_HOST`、下の「別のマシンで開発する」）を設定していると、その下に接続先の状態を区切って表示する（見分けられるように、どちらの区画にもマシン名の見出しを付け、メーターの並びをそろえる。手元のマシンはピンク、接続先は水色で表し、見出し、稼働計、Docker の区画で同じ色を使う。バッテリーの位置にはスワップを表示する）。実行中のエージェントの数はマシンごとの稼働計に表示し、コンテナの数は一覧の下の Docker の区画にだけ表示する。SSH の取得に失敗しても最後の成功から 60 秒以内は前回の結果を使う。期限を過ぎた場合や最初の取得に失敗した場合は `OFFLINE` と表示する。接続先に `agent-board` があればセッションの一覧を稼働計に使う。作業ディレクトリでワークスペースとセッションを一意に対応付けられるときは行にも同じ判定を使う。対応が曖昧な行には cmux の状態を使う。接続先には何もインストールしない。`cmux/sidebar-feed.py` が 15 秒おきに、自分自身のソースを SSH 越しに接続先の `python3` へ渡して実行し、結果を受け取る（接続は再利用する。パスワードの入力が必要な接続先は、接続できないので `OFFLINE` になる）。Git や Docker の応答が遅いときは、間に合わなかった値だけを省く。スワップは、物理メモリに対する使用量の割合で表示する（上限は OS が使用量に合わせて増減させるので、上限に対する割合は使わない）。

ワークスペースの行の 3 行目には、そのワークスペースの負荷（CPU とメモリ）を表示する。端末のプロセスとその子孫の合計で、CPU は 200% から黄、400% から赤、メモリは 4 GiB から黄、8 GiB から赤にする。メモリは RSS の合計なので、共有メモリは重複して数える。親プロセスから切り離されて常駐しているプロセスと、コンテナの中のプロセスは含まない。

別のマシンに接続したワークスペース（`cmux ssh`）は、プロセスが手元に無いので、3 行目には負荷の代わりに接続先の名前を表示する（切断されていれば赤）。cmux はこの種類のワークスペースのブランチを渡さないので、2 行目のブランチは、上記の常駐プロセスが接続先から取得した値で補う（`REMOTE_DEV_HOST` に接続したワークスペースだけ）。

ワークスペースの行に表示するポートからは、エージェント自身が内部用に開いているポート（Claude Code がセッションごとに 1 つ開く）を除く。開発用のサーバーではなく、表示しても開く対象が無いため。どのポートが該当するかは、`cmux/sidebar-feed.py` がリッスンしているプロセスを調べて渡す。

ワークスペースの一覧の下には、Docker の使用状況を表示する。ワークスペースと Docker の容量表示では M は MiB、G は GiB を表す。削除できる量（UNUSED）が 20 GiB 以上のときは黄にする。上に全体（実行中のコンテナの数、VM に割り当てたメモリに対する使用量、CPU、ディスクの使用量とそのうち削除できる量）、その下に compose のプロジェクトごとの内訳を、メモリの多い順に表示する（上限は 30 件で、残りは件数だけを表示する）。`docker stats` は 1 回に数秒かかるので、別のスレッドで 30 秒おきに取得する。Docker が起動していなければ表示しない。見出しは、Docker の印（サイドバーは SF Symbols 以外の画像を表示できないので、ロゴの形を四角形で描く）、コンテナが動いているマシンの名前、コンテナの数。

その下の 1 行は、GitHub で自分が対応すべき件数。目のアイコンはレビューを依頼されている PR、矢印は自分が作成したオープン中の PR（CI が失敗している PR があれば赤で件数を添える）、丸は、自分に割り当てられた Issue、自分が作成した Issue、自分のリポジトリの Issue（いずれも直近 1 年に更新されたもの）。同じ常駐プロセスが `gh` で 5 分おきに集計する。`gh` が無いマシンや、取得できないときは表示しない。

Ghostty もインストールしている。Ctrl+` のクイックターミナルは cmux に無いので、使うときは Ghostty を起動しておく。

## 別のマシンで開発する

開発の処理を常時稼働のマシンで実行し、手元では cmux で確認と指示だけをするためのコマンド。接続先の名前はこのリポジトリに書かず、手元の `~/.ssh/config` に `Host` を書いて、その名前を `~/.zshrc.local` に設定する。

```sh
export REMOTE_DEV_HOST=<エージェントを実行するユーザーの Host>
export REMOTE_SCREEN_HOST=<画面にログインするユーザーの Host>   # 同じなら不要
```

| コマンド | 動作 |
| --- | --- |
| `rshell [ディレクトリ]` | 接続先の同じ場所を、cmux のワークスペース（`cmux ssh`）で開く。既定はカレントディレクトリ。2 台のマシンは、ホームディレクトリの下を同じ配置にしておく |
| `rscreen [Host]` | 接続先の画面共有を開く |
| `rclaude [claude の引数]` | 接続先の、カレントディレクトリと同じ場所をワークスペースで開き、そこで Claude Code を起動する。`rclaude --continue` は直近のセッションの続き、`rclaude --resume` は選んで再開、引数なしは新しいセッション |
| `rclaude-yolo [claude の引数]` | `rclaude` と同じだが、権限確認をスキップして起動する（手元の `claude-yolo` に相当する） |
| `rtidy [-n]` | 接続先の cmux に残っている、使われていない端末とワークスペースを閉じる（`-n` は一覧表示だけ）。`rshell`、`rclaude`、`rrestore` は、ワークスペースを開く前に `rtidy` を実行する |
| `rrestore [-n]` | 接続先が再起動したあとに、再起動の前に実行中だった Claude Code のセッションをまとめて復元する（`-n` は一覧表示だけ） |

`rshell` で開いた端末で起動したエージェントは、サイドバーに状態が表示され、終わると通知が届く（上の「cmux の SSH 接続先で状態と通知を表示する」）。ワークスペースを閉じても、手元のマシンを閉じても、接続先のプロセスは残る。終了したセッションを同じ端末で `claude --continue` や `--resume` を使って再開すると、状態が表示されなくなる（cmux が、終了済みのセッションのイベントとして破棄する）。再開は新しい端末でする。

接続先が再起動すると、端末とセッションのプロセスは消える（会話の履歴は残る）。どの場所でどのセッションが実行中だったかは、接続先の `agent-sessions`（`remote/agent-sessions`）が、Claude Code のフック（開始、応答の終わり、終了）のたびに記録している（`~/.local/state/agent-sessions/<起動した時刻>.json`。端末で開いた対話セッションだけ）。`rrestore` はその記録を読み、前回の起動中に実行されていて今は実行されていないセッションを、1 つずつ `claude --resume` で復元する。実行中だった応答と処理は復元されない。復元するときは、ワークスペースのシェルに `claude --resume` を入力する（`cmux ssh --command` で直接起動した Claude Code は、終了すると端末ごと停止し、ワークスペースが閉じるため）。復元できなかったセッションがあれば、そのために開いたワークスペースを閉じ、終了コード 1 で終了する。Codex のセッションは、まだ対象にしていない。

手元でワークスペースを閉じても、接続先の cmux には端末とワークスペースが残り、増え続ける。接続先の `remote-tidy`（`remote/tidy`）が、閉じてよいものだけを選んで閉じる。閉じるのは、終了した端末、どの画面にも表示されておらず（クライアントが接続していない）シェルが入力を待っているだけの端末、端末が残らないワークスペース。何かを実行中の端末（エージェント、シェルスクリプト、バックグラウンドのジョブ）は、画面に表示されていなくても閉じない。手動で選んで閉じない（タイトルで見分けようとして、実行中のセッションを停止させたことがある）。

接続先の zsh は、カレントディレクトリを端末に通知する（`.zshrc`）。cmux はそれをワークスペースの場所として表示する。

接続先のエージェントは、手元のファイルを読めない。「最新のスクショ」や「Downloads のこれ」という指示が通じるように、`remote/mirror.py` が手元の `~/Pictures/Screenshots` と `~/Downloads` を接続先の同じ場所へ同期し続ける（`REMOTE_DEV_HOST` があるとき。端末のシェルが `remote/mirror.py` を起動する）。同期は一方向で、手元のファイルは読み取るだけ。接続先で作られたファイルは変更しない（接続先のエージェントがダウンロードしたファイルは、接続先にだけ残る）。手元で削除したファイルは、手元から送信したままのものに限って接続先でも削除する（送信したファイルは、サイズと更新時刻を添えて `~/.cache/remote-mirror/<接続先>/` に記録する。接続先で同じ名前で作り直されたファイルや、書き換えられたファイルは削除しない）。同じ名前のファイルが両方にあれば、手元のファイルで上書きする。フォルダの直下の変更は数秒で反映され、サブフォルダの中の変更は 5 分おきに反映される。

逆に、接続先のファイルは手元の `open` では開けない。接続先のエージェントは `show <ファイル>` を使う（`remote/show`。手元では `open` と同じ）。接続先では、そのファイルを接続先のマシンの中だけ（`127.0.0.1`、URL にトークンを含む、30 分アクセスが無ければ終了）に HTTP で配信し、開いてほしい URL をファイルに書き込む。手元の常駐プロセス（`show --listen`。cmux の端末のシェルがこのプロセスを起動する）がその URL を SSH 越しに読み取り、その接続先に接続しているワークスペースの cmux のブラウザで開く。手元が接続していないあいだの依頼は、30 分以内に接続すれば、そのときに開く。ファイルはコピーしない。以前 `show` で開いたブラウザがそのワークスペースにあれば、分割を増やさずに、そのブラウザに表示する。画像は、Claude Code が読み込めば端末にも表示される（上の「cmux の SSH 接続先で状態と通知を表示する」）。接続先の cmux のプログラムからブラウザのタブを作る方法（`cmux-tui tab create browser`）は、cmux 0.65.2 ではタブが作り直され続けて内容が表示されなかったので使っていない。

## マシン固有の設定

Git で管理したくない設定は `~/.zshrc.local` に書く。`.zshrc` が最後に読み込む。ツールのインストーラーが `~/.zshrc` に追記した行は、リポジトリの `.zshrc` に差分として現れるので、残すものは該当のセクションに整理し、マシン固有のものは `~/.zshrc.local` に移す。

特定の役割のマシン（常時稼働のサーバーなど）に固有の設定は、このリポジトリには含めない。そのマシンの構成を管理する側が、`--headless` で dotfiles をインストールしたうえで追加する。

## 誤操作の防止

`.zshrc` は、次のコマンドを実行前にブロックする。エイリアスを展開した後の形で判定し、`&&` や `;` に続くコマンド、`( )` や `if` の中のコマンド、`/bin/rm` のようにパスで指定したコマンドも対象にする。実行したいときは先頭に `\` を付ける。

- `git push origin main` など、保護したいブランチへの直接の push（オプションの有無や、`HEAD:main` のような refspec の書き方によらない）
- ルートやホームディレクトリ全体を削除する `rm -r`
- `code /` や入力ミスによる VSCode の起動

## 注意

Karabiner-Elements は、アプリから設定を変更するとリンクを実ファイルに置き換える。変更をリポジトリに取り込むには、ファイルをコピーしてからリンクを作成し直す。

```bash
cp ~/.config/karabiner/karabiner.json karabiner/karabiner.json
./install.sh --no-brew
```

Neovim のプラグインは初回の起動時に、`nvim/lazy-lock.json` に記録されたバージョンでインストールされる。完了したら `:checkhealth` で確認する。`:Lazy update` で更新すると `nvim/lazy-lock.json` が書き換わるので、動作を確認してからコミットする。ほかのマシンでは、pull したあとに `:Lazy restore` を実行すると同じバージョンになる。

## テスト

```bash
./scripts/test.sh
```

手元の設定は変更しない。同じテストを GitHub Actions でも実行する。

`scripts/fleet-cases.json` がマシンの色と取得期限、Codex の状態の共通表。`scripts/session-state-cases.json` と `scripts/duration-cases.json` の正は agent-notifier の `hooks/test/` にある。隣に正がある場合だけ写しと照合する。
