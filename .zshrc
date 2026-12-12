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

# 同じディレクトリを二重に入れない
typeset -U path

# Homebrew（Apple Silicon と Intel の両方に対応）。システムのコマンドを優先するため末尾に足す
for _brew_prefix in /opt/homebrew /usr/local; do
  if [[ -x $_brew_prefix/bin/brew ]]; then
    export HOMEBREW_PREFIX=$_brew_prefix
    path+=($_brew_prefix/bin $_brew_prefix/sbin)
    break
  fi
done
unset _brew_prefix

# 存在するディレクトリだけを PATH の先頭に足す
_path_prepend() {
  [[ -d $1 ]] && path=($1 $path)
}

export N_PREFIX="$HOME/.n"
_path_prepend "$HOME/bin"
_path_prepend "$N_PREFIX/bin"
_path_prepend "$HOME/.local/bin"
_path_prepend "$HOME/.antigravity/antigravity/bin"

# プロジェクトに入っているコマンドを名前だけで呼ぶ
path+=(./node_modules/.bin)

# ------------------------------
# ZIM Framework 初期化
# ------------------------------

ZIM_CONFIG_FILE=${ZDOTDIR:-$HOME}/.zimrc
ZIM_HOME=${ZDOTDIR:-${HOME}}/.zim
# モジュールが不足している場合はインストールし、init.zshを更新
if [[ ! ${ZIM_HOME}/init.zsh -nt ${ZIM_CONFIG_FILE:-${ZDOTDIR:-${HOME}}/.zimrc} ]]; then
  source ${HOMEBREW_PREFIX:-/opt/homebrew}/opt/zimfw/share/zimfw.zsh init
fi
source ${ZIM_HOME}/init.zsh

# ------------------------------
# ZIM モジュール設定
# ------------------------------

# カスタムプロンプトテーマの読み込み
source ${ZDOTDIR:-$HOME}/.tachibanayu24.zsh-theme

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
zmodload -F zsh/terminfo +p:terminfo
for key ('^[[A' '^P' ${terminfo[kcuu1]}) bindkey ${key} history-substring-search-up
for key ('^[[B' '^N' ${terminfo[kcud1]}) bindkey ${key} history-substring-search-down
for key ('k') bindkey -M vicmd ${key} history-substring-search-up
for key ('j') bindkey -M vicmd ${key} history-substring-search-down
unset key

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

# 代替コマンドは、入っている機械でだけ差し替える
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

# ------------------------------
# 誤操作の防止
# ------------------------------
# 入力したコマンドが危険な形のとき、実行前に止める。
# どうしても実行したいときは、先頭に \ を付ける（例: \git push origin main）。

# 止めるべきコマンドなら 0 を返す。$1 は入力したままの文字列
_is_dangerous_command() {
  local -a words
  words=(${(z)1})
  (( $#words )) || return 1

  case $words[1] in
    git)
      # 保護したいブランチへの直接の push
      case "${words[*]}" in
        'git push origin master'|'git push origin main'|'git push origin develop'|'git push origin staging'|'git push origin HEAD')
          return 0 ;;
      esac
      ;;
    rm)
      # ルートやホームを丸ごと消す再帰削除
      local recursive=0 w
      for w in ${words[2,-1]}; do
        case $w in
          --recursive) recursive=1 ;;
          --*) ;;
          -*) [[ $w == *[rR]* ]] && recursive=1 ;;
        esac
      done
      (( recursive )) || return 1
      for w in ${words[2,-1]}; do
        case ${w//\"/} in
          /|'/*'|'~'|'~/'|'~/*'|'$HOME'|'$HOME/'|'$HOME/*'|$HOME|$HOME/|"$HOME/*")
            return 0 ;;
          .|'*'|./|'./*')
            [[ $PWD == / || $PWD == $HOME ]] && return 0 ;;
        esac
      done
      ;;
    code)
      # ルートや打ち間違いで VSCode を開く
      case "${words[*]}" in
        'code /'|'code ,'|'code ,.'|'code .,') return 0 ;;
      esac
      ;;
  esac
  return 1
}

_block_dangerous_command() {
  if _is_dangerous_command "$1"; then
    print -P "%F{yellow}[Warn] If you want to run this command, escape it with a '\\\\'.%f"
    kill -INT 0
  fi
}

setopt prompt_subst
autoload -Uz add-zsh-hook
add-zsh-hook preexec _block_dangerous_command

# ------------------------------
# 機械ごとの設定
# ------------------------------

# 機械の種類ごとの設定（install.sh --profile が zsh/<profile>.zsh をここにリンクする）
[[ -f "$HOME/.config/dotfiles/profile.zsh" ]] && source "$HOME/.config/dotfiles/profile.zsh"
# Git で管理しない、この機械だけの設定。インストーラーが追記する行もここへ移す
[[ -f "$HOME/.zshrc.local" ]] && source "$HOME/.zshrc.local"
