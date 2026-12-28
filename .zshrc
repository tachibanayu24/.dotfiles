# ------------------------------
# Zsh基本設定
# ------------------------------

# History設定
HISTSIZE=10000
SAVEHIST=10000
HISTFILE=~/.zsh_history
setopt HIST_IGNORE_ALL_DUPS

# ディレクトリ移動
setopt AUTO_CD              # cdなしでディレクトリ移動
setopt AUTO_PUSHD           # cd履歴をスタックに保存
setopt PUSHD_IGNORE_DUPS    # 重複したディレクトリをスタックに追加しない

# Emacsキーバインド
bindkey -e

# パス区切り文字をWORDCHARSから削除
WORDCHARS=${WORDCHARS//[\/]}

# ------------------------------
# PATH設定
# ------------------------------

# 同じディレクトリを重複して追加しない
typeset -U path

# Homebrew（Apple Silicon と Intel の両方に対応）。システムのコマンドを優先するため末尾に追加する
for _brew_prefix in /opt/homebrew /usr/local; do
  if [[ -x $_brew_prefix/bin/brew ]]; then
    export HOMEBREW_PREFIX=$_brew_prefix
    path+=($_brew_prefix/bin $_brew_prefix/sbin)
    break
  fi
done
unset _brew_prefix

# 存在するディレクトリだけを PATH の先頭に追加する
_path_prepend() {
  [[ -d $1 ]] && path=($1 $path)
}

export N_PREFIX="$HOME/.n"
_path_prepend "$HOME/bin"
_path_prepend "$N_PREFIX/bin"
_path_prepend "$HOME/.local/bin"
_path_prepend "$HOME/.antigravity/antigravity/bin"

# ------------------------------
# ZIM Framework 初期化
# ------------------------------

ZIM_CONFIG_FILE=${ZDOTDIR:-$HOME}/.zimrc
ZIM_HOME=${ZDOTDIR:-${HOME}}/.zim
_zimfw=${HOMEBREW_PREFIX:-/opt/homebrew}/opt/zimfw/share/zimfw.zsh
# モジュールが不足している場合はインストールし、init.zshを更新
if [[ -r $_zimfw && ! ${ZIM_HOME}/init.zsh -nt ${ZIM_CONFIG_FILE} ]]; then
  source $_zimfw init
fi
unset _zimfw

if [[ -r ${ZIM_HOME}/init.zsh ]]; then
  source ${ZIM_HOME}/init.zsh
  # カスタムプロンプトテーマの読み込み（zim のモジュールを前提にしている）
  source ${ZDOTDIR:-$HOME}/.tachibanayu24.zsh-theme
else
  # zimfw がまだインストールされていないマシンでは、標準のプロンプトのまま起動する
  print -u2 "zimfw が見つからないため、プロンプトと補完の設定をスキップしました（brew install zimfw でインストールできます）"
fi

# zim の environment モジュールが有効にする NO_CLOBBER を解除する（> での上書きと >> での新規作成を許可する）
unsetopt NO_CLOBBER

# プロジェクトにインストールされているコマンドを名前だけで呼び出せるようにする。検索順はほかのどのコマンドよりも後にする
path+=(./node_modules/.bin)

# ------------------------------
# ZIM モジュール設定
# ------------------------------

# 補完設定
zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}'
if (( $+commands[fzf] )); then
  # Recommended fzf-tab configuration (per https://github.com/Aloxaf/fzf-tab)
  zstyle ':completion:*:git-checkout:*' sort false
  zstyle ':completion:*:descriptions' format '[%d]'
  [[ -n ${LS_COLORS-} ]] && zstyle ':completion:*' list-colors ${(s.:.)LS_COLORS}
  zstyle ':completion:*' menu no
  zstyle ':fzf-tab:*' use-fzf-default-opts yes
  zstyle ':fzf-tab:*' switch-group '<' '>'
  zstyle ':fzf-tab:*' fzf-flags --bind=tab:accept
  (( $+functions[enable-fzf-tab] )) && enable-fzf-tab
  if (( $+commands[eza] )); then
    zstyle ':fzf-tab:complete:cd:*' fzf-preview 'eza -1 --color=always $realpath'
  else
    zstyle ':fzf-tab:complete:cd:*' fzf-preview 'ls -1 $realpath'
  fi
fi
# zsh-autosuggestions
# 最後のモジュールの場合、自動ウィジェット再バインドを無効化
ZSH_AUTOSUGGEST_MANUAL_REBIND=1

# zsh-syntax-highlighting
# 使用するハイライターを設定
# @see https://github.com/zsh-users/zsh-syntax-highlighting/blob/master/docs/highlighters.md
ZSH_HIGHLIGHT_HIGHLIGHTERS=(main brackets)

# ------------------------------
# Post-init モジュール設定
# ------------------------------

# zsh-history-substring-search
# 矢印キーで履歴検索を可能にする
if (( $+widgets[history-substring-search-up] )); then
  zmodload -F zsh/terminfo +p:terminfo
  for key ('^[[A' '^P' ${terminfo[kcuu1]}) bindkey ${key} history-substring-search-up
  for key ('^[[B' '^N' ${terminfo[kcud1]}) bindkey ${key} history-substring-search-down
  for key ('k') bindkey -M vicmd ${key} history-substring-search-up
  for key ('j') bindkey -M vicmd ${key} history-substring-search-down
  unset key
fi

# ------------------------------
# エイリアス
# ------------------------------

alias ..='cd ..'
alias ~='cd ~'
alias mv='mv -i'
alias cp='cp -i'
alias mkdir='mkdir -p'
alias c='clear'
alias g='git'
alias grep='grep --color=auto'
alias dc="docker compose"
alias reload='exec $SHELL -l'
alias python='python3'
alias ports='lsof -iTCP -sTCP:LISTEN -n -P'  # listen 中のポートと PID を一覧
alias claude-yolo='claude --dangerously-skip-permissions'

# cmux の差分ビュー（横のブラウザペインに開く）
if (( $+commands[cmux] )); then
  alias cdl='cmux diff --last-turn'  # エージェントが直前のターンで変更した差分
  alias cdb='cmux diff --branch'     # ブランチ全体（マージ元との差分）
  alias cdu='cmux diff --unstaged'   # 未ステージの変更
fi

# 代替コマンドは、インストールされているマシンでだけ置き換える
(( $+commands[nvim] )) && alias vim='nvim'
(( $+commands[bat] )) && alias cat='bat'
if (( $+commands[eza] )); then
  alias ls='eza --icons --git'
  alias ll='eza -l --icons --git'
  alias la='eza -la --icons --git'
  alias lt='eza -T -L 2 --icons --git'    # ツリー、深さ 2
  alias lta='eza -Ta -L 2 --icons --git'  # ツリー + hidden、深さ 2
  alias ltt='eza -T -L 3 --icons --git'   # ツリー、深さ 3
  alias ltta='eza -Ta -L 3 --icons --git' # ツリー + hidden、深さ 3

  # tree関数（除外パターンと深さを指定）。eza バックエンド。
  # 使い方: tree                    → depth 2、フィルタなし
  #         tree node_modules       → depth 2、node_modules を除外
  #         tree node_modules 3     → depth 3、node_modules を除外
  tree() {
    local depth="${2:-2}"
    if [[ -n "$1" ]]; then
      eza -T -L "$depth" -I "$1" --icons --git
    else
      eza -T -L "$depth" --icons --git
    fi
  }
fi

# ------------------------------
# 外部ツール設定
# ------------------------------

# Google Cloud SDK
if [[ -d "$HOME/google-cloud-sdk" ]]; then
  [[ -x /usr/local/bin/python3 ]] && export CLOUDSDK_PYTHON=/usr/local/bin/python3
  [[ -f "$HOME/google-cloud-sdk/path.zsh.inc" ]] && source "$HOME/google-cloud-sdk/path.zsh.inc"
  [[ -f "$HOME/google-cloud-sdk/completion.zsh.inc" ]] && source "$HOME/google-cloud-sdk/completion.zsh.inc"
fi

# mise（go / node / pnpm / python / terraform 等のバージョン管理。.mise.toml/.tool-versions を解決）
if (( $+commands[mise] )); then
  eval "$(mise activate zsh)"
fi

# iOS と Android のビルド環境（インストールされているマシンでだけ設定する）
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi
if [[ -d "$HOME/Library/Android/sdk" ]]; then
  export ANDROID_HOME="$HOME/Library/Android/sdk"
  export ANDROID_SDK_ROOT="$ANDROID_HOME"
  path+=("$ANDROID_HOME/emulator" "$ANDROID_HOME/platform-tools")
fi

# ------------------------------
# 誤操作の防止
# ------------------------------
# 危険な形のコマンドを、実行前にブロックする。エイリアスを展開した後の形で判定するので、
# g push origin main のような書き方や、&& に続くコマンドも対象になる。
# どうしても実行したいときは、先頭に \ を付ける（例: \git push origin main）。

# >>> guards（scripts/test-guards.zsh がこの範囲を読み込む）

# words の先頭に並ぶオプションを取り除く。$1 は、次の単語を引数に取るオプションのパターン
_drop_options() {
  while [[ $words[1] == -* ]]; do
    [[ -n $1 && $words[1] == ${~1} ]] && shift words
    (( $#words )) && shift words
  done
}

# words（git のコマンド）が、保護したいブランチへの直接の push なら 0 を返す
_pushes_protected_branch() {
  local -a args
  local w ref
  shift words
  _drop_options '(-[Cc]|--git-dir|--work-tree|--namespace|--config-env)'
  [[ $words[1] == push ]] || return 1
  shift words
  # オプションは、リポジトリや refspec の後ろにも書ける
  while (( $#words )); do
    if [[ $words[1] == -* ]]; then
      _drop_options '(-o|--push-option|--repo|--receive-pack|--exec|--recurse-submodules)'
    else
      args+=(${(Q)words[1]})
      shift words
    fi
  done
  [[ $args[1] == origin ]] || return 1
  # refspec は [+]<送信元>[:<宛先>]。宛先を省略すると、送信元と同じ名前のブランチになる
  for w in ${args[2,-1]}; do
    ref=${${w#+}##*:}
    [[ ${ref#refs/heads/} == (master|main|develop|staging|HEAD) ]] && return 0
  done
  return 1
}

# 単純コマンド 1 つ（単語の配列）がブロックの対象なら 0 を返す
_is_dangerous_simple_command() {
  emulate -L zsh
  local -a words
  words=("$@")

  # 前に付く予約語、代入、sudo、command などを取り除き、実際に実行されるコマンドを先頭にする
  while (( $#words )); do
    case $words[1] in
      if|then|elif|else|while|until|do|'!'|'{') shift words ;;
      [A-Za-z_]*=*) shift words ;;
      sudo) shift words; _drop_options '-[ughpCDRTU]' ;;
      env) shift words; _drop_options '-[uCPS]' ;;
      exec) shift words; _drop_options '-a' ;;
      command|noglob|nocorrect|time|nohup) shift words; _drop_options ;;
      *) break ;;
    esac
  done
  (( $#words )) || return 1
  # 先頭に \ を付けたコマンドはブロックしない（パスで指定したコマンドも同じ）
  [[ $words[1] == \\* ]] && return 1

  case ${words[1]:t} in
    git)
      _pushes_protected_branch && return 0
      ;;
    rm)
      # ルートやホームディレクトリ全体を削除する再帰削除
      local recursive=0 options_done=0 w v quoting
      local -a targets
      for w in ${words[2,-1]}; do
        if (( ! options_done )) && [[ $w == -* ]]; then
          case $w in
            --) options_done=1 ;;
            --recursive) recursive=1 ;;
            --*) ;;
            *) [[ $w == *[rR]* ]] && recursive=1 ;;
          esac
        else
          targets+=($w)
        fi
      done
      (( recursive )) || return 1

      for w in $targets; do
        # 引用符の種類を判定し、引用符を外した文字列を取り出す
        if [[ $w == \'*\' ]]; then
          quoting=single; v=${w[2,-2]}
        elif [[ $w == *\"* ]]; then
          quoting=double; v=${w//\"/}
        else
          quoting=none; v=$w
        fi
        # 連続する / は、1 つの / と同じ場所を指す
        while [[ $v == *//* ]]; do v=${v//\/\//\/}; done

        # ルート
        [[ $v == / ]] && return 0
        [[ $quoting == none && $v == '/*' ]] && return 0

        # 展開済みのホームディレクトリのパス（どの引用符でも同じ場所を指す）
        [[ $v == $HOME || $v == $HOME/ ]] && return 0
        [[ $quoting != single && $v == "$HOME/*" ]] && return 0

        # $HOME と ${HOME}（単一引用符の中では展開されない）
        if [[ $quoting != single ]]; then
          case $v in
            '$HOME'|'$HOME/'|'$HOME/*'|'${HOME}'|'${HOME}/'|'${HOME}/*') return 0 ;;
          esac
        fi

        # ~ と、カレントディレクトリの全体（引用符の中では展開されない）
        if [[ $quoting == none ]]; then
          case $v in
            '~'|'~/'|'~/*') return 0 ;;
            .|./|'*'|'./*') [[ $PWD == / || $PWD == $HOME ]] && return 0 ;;
          esac
        fi
      done
      ;;
    code)
      # ルートや入力ミスで VSCode を開くコマンド
      case "${words[*]}" in
        'code /'|'code ,'|'code ,.'|'code .,') return 0 ;;
      esac
      ;;
  esac
  return 1
}

# コマンドの全文を ; && || | ( ) などで区切り、ブロックの対象になる単純コマンドが 1 つでもあれば 0 を返す
_is_dangerous_command() {
  emulate -L zsh
  local -a words segment
  local w
  words=(${(z)1} ';')
  for w in $words; do
    case $w in
      ';'|'&&'|'||'|'|'|'|&'|'&'|'&!'|'&|'|'('|')'|';;'|';&'|';|')
        if (( $#segment )) && _is_dangerous_simple_command $segment; then
          return 0
        fi
        segment=()
        ;;
      *) segment+=($w) ;;
    esac
  done
  return 1
}

# preexec フック。$1 は入力したままの文字列、$3 はエイリアスを展開した全文
_block_dangerous_command() {
  if _is_dangerous_command "${3:-$1}"; then
    print -P "%F{yellow}[Warn] If you want to run this command, escape it with a '\\\\'.%f"
    kill -INT 0
  fi
}

# <<< guards

setopt prompt_subst
autoload -Uz add-zsh-hook
add-zsh-hook preexec _block_dangerous_command

# ------------------------------
# cmux
# ------------------------------

# 色が設定されていないワークスペースに、cmux.json のパレットと同じくすんだ 6 色から 1 つを設定する。
# 色はワークスペースの ID から決まるので、何度実行しても同じ色になる。手動で設定した色は変更しない。
_cmux_auto_color() {
  [[ -n "$CMUX_WORKSPACE_ID" ]] || return 0
  local ws="${1:-$CMUX_WORKSPACE_ID}"
  cmux sidebar-state --workspace "$ws" 2>/dev/null | grep -q '^color=none$' || return 0
  local -a colors=('#3c4a6f' '#52476f' '#3d5a72' '#485a3e' '#5f4f3d' '#673b4a')
  local sum; sum=$(print -rn -- "$ws" | cksum | cut -d' ' -f1)
  cmux workspace-action --workspace "$ws" --action set-color \
    --color "${colors[$(( sum % ${#colors} + 1 ))]}" >/dev/null 2>&1
}
# シェルの起動を待たせないよう、バックグラウンドで実行する
[[ -n "$CMUX_WORKSPACE_ID" ]] && { _cmux_auto_color &! }

# このワークスペースに開いている差分ビューを閉じる（開くたびにペインが増えないように）
_cmux_diff_views() {
  command cmux tree --workspace "$CMUX_WORKSPACE_ID" 2>/dev/null \
    | grep 'cmux-diff-viewer://' | grep -o 'surface:[0-9]*'
}
_cmux_close_diff_views() {
  [[ -n "$CMUX_WORKSPACE_ID" ]] || return 0
  local s
  for s in $(_cmux_diff_views); do
    command cmux close-surface --surface "$s" >/dev/null 2>&1
  done
}

# 差分ビューを開く。前のビューを閉じてから開き、cmux がときどき Broken pipe を返すとき（0.65.2）は再試行する
_cmux_diff() {
  local out rc i input=
  # 標準入力のパッチ（`cmux diff -`）は、再試行できるように一度ファイルへ保存する
  if (( ${@[(I)-]} )) && [[ ! -t 0 ]]; then
    input=$(mktemp) && cat > "$input"
  fi
  _cmux_close_diff_views
  for i in {1..5}; do
    if [[ -n "$input" ]]; then
      out=$(command cmux "$@" < "$input" 2>&1); rc=$?
    else
      out=$(command cmux "$@" 2>&1); rc=$?
    fi
    [[ "$out" == *"Broken pipe"* ]] || break
    sleep 0.5
  done
  [[ -n "$input" ]] && rm -f "$input"
  print -r -- "$out"
  return $rc
}

# cmux の、そのままでは失敗する呼び出しを修正して渡す（0.65.2）
# - `cmux restore --surface`: 再起動のあと、自動で再開するペインに cmux が入力するコマンド。ドックのペインでは
#   呼び出し元のペインを特定できずに失敗するので、ペインの ID を追加する
# - `cmux diff`: _cmux_diff を経由させる
cmux() {
  if [[ $# -eq 2 && "$1" == restore && "$2" == --surface && -n "$CMUX_SURFACE_ID" ]]; then
    command cmux restore --surface "$CMUX_SURFACE_ID"
  elif [[ "$1" == diff ]]; then
    _cmux_diff "$@"
  else
    command cmux "$@"
  fi
}

# 全セッションを一覧表示する HOME の画面（Cmd+0）のサーバーを起動する。インストールされているマシンだけ。
# このサーバーも cmux に問い合わせるので、cmux の中のシェルから起動する。既に動作していれば、すぐ終了する
[[ -n "$CMUX_WORKSPACE_ID" && -x "$HOME/.local/bin/agent-home" ]] && {
  "$HOME/.local/bin/agent-home" </dev/null &>/dev/null &!
}

# ------------------------------
# 別のマシンで開発する
# ------------------------------

# >>> remote
# 開発の処理を別のマシン（常時稼働のサーバー）で実行し、このマシンでは cmux で確認と指示だけをするためのコマンド。
# 接続先は ~/.zshrc.local の REMOTE_DEV_HOST に書く（~/.ssh/config の Host の名前。このリポジトリには書かない）。
# 2 台のマシンは、ホームディレクトリの下を同じ配置にしておく
_remote_dev_host() {
  [[ -n "$REMOTE_DEV_HOST" ]] && return 0
  print -u2 "REMOTE_DEV_HOST が設定されていません。~/.zshrc.local に、~/.ssh/config の Host の名前を設定してください"
  return 1
}

# rshell [ディレクトリ]: 接続先の同じ場所を、cmux のワークスペースで開く（既定はカレントディレクトリ）。
# 接続先で起動したエージェントは、手元と同じようにサイドバーに状態が表示され、終わると通知が届く。
# ワークスペースを閉じても、このマシンを閉じても、接続先のプロセスは残る
rshell() {
  _remote_dev_host || return 1
  local dir=${${1:-$PWD}:A} there
  there=$(_remote_place $dir) || return 1
  _remote_tidy
  # 初期コマンドは端末のプロセスそのものになり、終了すると端末ごと閉じる。そのため、最後にログインシェルへ置き換える
  command cmux ssh "$REMOTE_DEV_HOST" --name "${dir:t}" --command "cd $there && exec zsh -li"
}

# rclaude [claude の引数]: 接続先の、カレントディレクトリと同じ場所をワークスペースで開き、そこで Claude Code を起動する。
# rclaude --continue は直近のセッションの続き、rclaude --resume は選んで再開、引数なしは新しいセッション
rclaude() {
  _remote_dev_host || return 1
  local dir=${PWD:A} there opened
  there=$(_remote_place $dir) || return 1
  _remote_tidy
  opened=$(command cmux ssh "$REMOTE_DEV_HOST" --name "${dir:t}" --command "cd $there && exec zsh -li" < /dev/null 2> /dev/null) \
    && [[ "$opened" =~ 'workspace:[0-9]+' ]] || { print -u2 "ワークスペースを開けませんでした: ${dir:t}"; return 1 }
  _remote_type $MATCH "claude${@:+ ${(j: :)${(q)@}}}" || { print -u2 "接続先のシェルが起動しないため、claude を実行できませんでした: ${dir:t}"; return 1 }
}

# rclaude-yolo [claude の引数]: rclaude と同じだが、権限確認をスキップして起動する（手元の claude-yolo に相当する）
rclaude-yolo() { rclaude --dangerously-skip-permissions "$@" }

# rtidy [-n]: 接続先の cmux に残っている、使われていない端末とワークスペースを閉じる（-n は一覧表示だけ）。
# 手元でワークスペースを閉じても、接続先には端末が残り、増え続ける。閉じるのは、終了した端末、どの画面にも表示されておらず
# シェルが入力を待っているだけの端末、端末が残らないワークスペース（選び方は remote/tidy）。何かを実行中の端末は閉じない。
# rshell、rclaude、rrestore は、ワークスペースを開く前に rtidy を実行する
rtidy() {
  _remote_dev_host || return 1
  command ssh -o BatchMode=yes -o ConnectTimeout=5 "$REMOTE_DEV_HOST" "~/.local/bin/remote-tidy${1:+ ${(q)1}}" < /dev/null
}
_remote_tidy() { rtidy > /dev/null 2>&1; return 0 }

# 手元のパス $1 を、接続先での表記（~/…）に変換する。ホームディレクトリの下でなければ失敗する
_remote_place() {
  local home=${HOME:A}
  if [[ $1 == $home ]]; then
    print -r -- "~/"
  elif [[ $1 == $home/* ]]; then
    print -r -- "~/${(q)1#$home/}"
  else
    print -u2 "ホームディレクトリの下にない場所は開けません: $1"
    return 1
  fi
}

# ワークスペース $1 のシェルに、コマンド $2 を入力する。
# 初期コマンドとして起動した claude は、終了すると端末ごと停止し、ワークスペースが閉じる（後ろにシェルを続けても残らない）。
# シェルから起動した claude は、終了してもシェルに戻る
_remote_type() {
  local i
  # プロンプトが表示される前に入力すると、接続途中の処理に入力を読み取られる
  for i in {1..${REMOTE_READY_SECONDS:-20}}; do
    [[ -n "${$(command cmux read-screen --workspace $1 < /dev/null 2> /dev/null)//[[:space:]]/}" ]] && break
    (( i == ${REMOTE_READY_SECONDS:-20} )) && return 1
    sleep 1
  done
  # --paste を付けないと、cmux が文字列の中の \n を Enter に変換し、途中で実行される
  command cmux send --workspace $1 --paste "$2" < /dev/null > /dev/null 2>&1 || return 1
  command cmux send-key --workspace $1 enter < /dev/null > /dev/null 2>&1
}

# rrestore [-n]: 接続先が再起動したあとに、再起動の前に実行中だった Claude Code のセッションをまとめて復元する。
# 接続先の agent-sessions が記録した場所とセッション ID を読み、1 つずつ rshell と同じ形のワークスペースで再開する。
# -n は、ワークスペースを開かずに一覧だけを表示する。既に実行中のセッションは対象にならないので、何度実行してもよい。
# 復元できなかったセッションがあれば、終了コード 1 で終了する
rrestore() {
  _remote_dev_host || return 1
  local listing cwd id name opened count=0 failed=0
  listing=$(command ssh -o BatchMode=yes -o ConnectTimeout=5 "$REMOTE_DEV_HOST" '~/.local/bin/agent-sessions --lost') || {
    print -u2 "接続先からセッションの一覧を取得できませんでした: $REMOTE_DEV_HOST"; return 1
  }
  [[ "$1" == -n ]] || _remote_tidy
  while IFS=$'\t' read -r cwd id name; do
    [[ -n "$cwd" && "$id" =~ '^[0-9a-f-]+$' ]] || continue
    count=$((count + 1))
    print -r -- "${cwd:t}  ${name:-$id}"
    [[ "$1" == -n ]] && continue
    # 再起動の直後は、cmux の最初の接続が失敗することがある。失敗したら 1 回だけ再試行する
    opened=$(_remote_resume "$cwd" "$id") || { sleep 3; opened=$(_remote_resume "$cwd" "$id") } || {
      print -u2 "  セッションを復元できませんでした: ${cwd:t}"; failed=1; continue
    }
    # --name が効かず、連番の名前になることがある（cmux 0.65.2）。開いたあとに名前を設定し直す
    [[ "$opened" =~ 'workspace:[0-9]+' ]] && command cmux rename-workspace --workspace "$MATCH" "${cwd:t}" < /dev/null > /dev/null 2>&1
  done <<< "$listing"
  (( count )) || print "復元するセッションはありません"
  return $failed
}

# 接続先の場所 $1 をワークスペースで開き、そのシェルに claude --resume $2 を入力する。
# 入力できなければ、開いたワークスペースを閉じる（再試行のたびに、使われないワークスペースを増やさない）
_remote_resume() {
  local opened space
  opened=$(command cmux ssh "$REMOTE_DEV_HOST" --name "${1:t}" --no-focus \
    --command "cd ${(q)1} && exec zsh -li" < /dev/null 2> /dev/null) || return 1
  [[ "$opened" =~ 'workspace:[0-9]+' ]] || return 1
  space=$MATCH
  _remote_type $space "claude --resume $2" || {
    command cmux close-workspace --workspace $space < /dev/null > /dev/null 2>&1
    return 1
  }
  print -r -- "$opened"
}

# rscreen [Host]: 接続先の画面共有を開く。既定は REMOTE_SCREEN_HOST（画面にログインするユーザーが違うとき）、無ければ REMOTE_DEV_HOST
rscreen() {
  local host=${1:-${REMOTE_SCREEN_HOST:-$REMOTE_DEV_HOST}} target
  [[ -n "$host" ]] || { _remote_dev_host; return 1 }
  target=$(ssh -G "$host" | awk '$1 == "user" { u = $2 } $1 == "hostname" { h = $2 } END { print u "@" h }')
  [[ $target == ?*@?* ]] || { print -u2 "SSH の設定から接続先を取得できませんでした: $host"; return 1 }
  open "vnc://$target"
}
# <<< remote

# cmux ssh で接続した先のシェルでは、カレントディレクトリを端末に通知する（cmux のサイドバーに表示される）。
# 手元の端末では、cmux のシェル統合が通知する
if [[ -n "$CMUX_TUI_SOCKET" && -o interactive && -t 1 ]]; then
  _report_cwd() { printf '\e]7;file://%s%s\a' "$HOST" "$PWD" }
  autoload -Uz add-zsh-hook
  add-zsh-hook chpwd _report_cwd
  _report_cwd
fi

# ------------------------------
# エージェントが使うシェル
# ------------------------------

# Claude Code は、この設定を読み込んだシェルの alias と関数を保存し、コマンドを実行するたびに使う。
# エージェントは標準のコマンドを前提に入力するので、置き換えたままだと別の意味になる
# （ls -t <dir> が eza --time=<dir> になり、入力を待ったまま停止する。mv -i は確認を待つ）。
# エージェントのシェルでは alias をすべて解除し、コマンドと同じ名前の関数も削除する
if [[ -n "$CLAUDECODE" ]]; then
  unalias -a
  (( $+functions[tree] )) && unfunction tree
fi

# ------------------------------
# マシン固有の設定
# ------------------------------

# Git で管理しない設定。インストーラーが ~/.zshrc に追記した行のうち、マシン固有のものもこのファイルへ移す
[[ -f "$HOME/.zshrc.local" ]] && source "$HOME/.zshrc.local"

# サイドバーにマシンの状態（バッテリー、CPU、メモリ、通信量）を渡す常駐プロセスを起動する。
# cmux は cmux の中で起動したプロセスからの接続しか受け付けないので、ここで起動する。既に動作していれば、すぐ終了する。
# 別のマシンの状態も収集するので、接続先（REMOTE_DEV_HOST）を設定する上の ~/.zshrc.local を読み込んだあとに起動する
[[ -n "$CMUX_WORKSPACE_ID" && -r "$HOME/.config/cmux/sidebar-feed.py" ]] && {
  /usr/bin/python3 "$HOME/.config/cmux/sidebar-feed.py" </dev/null &>/dev/null &!
}

# スクリーンショットと Downloads を別のマシンへ同期し続ける常駐プロセスを起動する（接続先のエージェントが「最新のスクショ」を読めるように）。
# 端末から起動するのは、launchd から起動すると Downloads の読み取り許可を別に求められるため。既に動作していれば、すぐ終了する。
# SSH の接続先（別のマシン自身）では起動しない
[[ -n "$REMOTE_DEV_HOST" && -z "$SSH_CONNECTION" && -r "$HOME/.config/remote/mirror.py" ]] && {
  /usr/bin/python3 "$HOME/.config/remote/mirror.py" </dev/null &>/dev/null &!
}

# 接続先のエージェントが show で表示を依頼したファイルを、cmux のブラウザで開く常駐プロセスを起動する。
# cmux は cmux の中で起動したプロセスからの操作しか受け付けないので、cmux の端末から起動する。既に動作していれば、すぐ終了する
[[ -n "$REMOTE_DEV_HOST" && -n "$CMUX_WORKSPACE_ID" && -z "$SSH_CONNECTION" && -x "$HOME/.local/bin/show" ]] && {
  "$HOME/.local/bin/show" --listen </dev/null &>/dev/null &!
}

# ------------------------------
# cmux の SSH 接続先
# ------------------------------

# cmux は、接続先の端末の PATH の先頭に claude と codex の shim を追加し、エージェントの状態と通知を
# 端末ごとに送信する。上の設定が PATH を組み立て直すと本来のコマンドが先に見つかり、Codex は常駐プロセス（app-server）の
# 環境でフックを実行するので、どの端末にも届かなくなる。PATH を変更する設定がすべて終わった最後に、shim を先頭へ戻す
# >>> cmux-shims
if [[ -n "$CMUX_TUI_SOCKET" ]]; then
  _shims=${XDG_DATA_HOME:-$HOME/.local/share}/cmux-tui/shims
  [[ -d $_shims ]] && path=($_shims ${path:#$_shims})
  unset _shims
fi
# <<< cmux-shims

# cmux の接続先の端末は、画像（Kitty graphics）を手元まで転送する。しかし端末名を libghostty と名乗り、
# Claude Code（2.1.358）はこの名前を画像に対応した端末として扱わないので、読み込んだ画像が表示されない。そのため表示を強制する
# >>> cmux-images
[[ -n "$CMUX_TUI_SOCKET" ]] && export CLAUDE_CODE_FORCE_TERMINAL_IMAGES=1
# <<< cmux-images
