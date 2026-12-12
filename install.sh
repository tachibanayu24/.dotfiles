#!/bin/bash
# dotfiles のセットアップ。何度流しても同じ結果になる。途中で質問しない。
set -euo pipefail

REPO_URL="https://github.com/tachibanayu24/.dotfiles.git"
DEFAULT_DOTPATH="$HOME/Workspace/tachibanayu24/.dotfiles"
STATE_DIR="$HOME/.config/dotfiles"
PROFILE_LINK="$STATE_DIR/profile.zsh"
BACKUP_ROOT="$HOME/.dotfiles-backup"

PROFILE=""
RUN_BREW=1
DRY_RUN=0
BACKUP_DIR=""
FAILURES=""

usage() {
    cat <<'USAGE'
dotfiles のセットアップ。何度流しても同じ結果になる。途中で質問しない。

  ./install.sh                     前回と同じプロファイル（初回は macbook）
  ./install.sh --profile server    画面のない常駐機向け
  ./install.sh --no-brew           Homebrew とパッケージの導入を飛ばす
  ./install.sh --dry-run           何をするかだけ表示する

リポジトリを取得する前の新しい Mac では、次の 1 行で始められる。
  curl -fsSL https://raw.githubusercontent.com/tachibanayu24/.dotfiles/master/install.sh | bash -s -- --profile macbook
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --profile)
            [ $# -ge 2 ] || { echo "--profile には macbook か server を指定する" >&2; exit 2; }
            PROFILE="$2"; shift 2 ;;
        --profile=*) PROFILE="${1#--profile=}"; shift ;;
        --no-brew) RUN_BREW=0; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "不明な引数: $1" >&2; usage >&2; exit 2 ;;
    esac
done

run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "  (dry-run) $*"
    else
        "$@"
    fi
}

# 失敗を記録して先へ進む。最後にまとめて表示し、終了コードに反映する
fail() {
    echo "! $1" >&2
    FAILURES="${FAILURES}  - $1"$'\n'
}

# .zshrc と同じ順で Homebrew を探す
find_brew() {
    if [ -x /opt/homebrew/bin/brew ]; then
        echo /opt/homebrew/bin/brew
    elif [ -x /usr/local/bin/brew ]; then
        echo /usr/local/bin/brew
    elif command -v brew >/dev/null 2>&1; then
        command -v brew
    fi
}

ensure_brew() {
    BREW="$(find_brew)"
    if [ -z "$BREW" ]; then
        echo "Homebrew を入れる（管理者のパスワードを求められることがある）"
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "  (dry-run) Homebrew の公式インストーラーを実行"
            BREW="brew"
            return 0
        fi
        # 途中で切れたスクリプトを実行しないよう、取得し終えてから流す
        local installer
        installer="$(mktemp)"
        if ! curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh -o "$installer"; then
            rm -f "$installer"
            echo "Homebrew のインストーラーを取得できなかった" >&2
            exit 1
        fi
        NONINTERACTIVE=1 /bin/bash "$installer"
        rm -f "$installer"
        BREW="$(find_brew)"
        [ -n "$BREW" ] || { echo "Homebrew の導入に失敗した" >&2; exit 1; }
    fi
    local shellenv
    shellenv="$("$BREW" shellenv)"
    eval "$shellenv"
}

# このスクリプトがリポジトリの中から呼ばれていなければ、取得してから実行し直す
SCRIPT_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
if [ -z "$SCRIPT_DIR" ] || [ ! -f "$SCRIPT_DIR/Brewfile" ]; then
    echo "=== リポジトリを取得する ==="
    if [ -e "$DEFAULT_DOTPATH" ]; then
        # 既にあるものは書き換えない。このスクリプトと同じ使い方ができる版かだけ確かめる
        if [ ! -f "$DEFAULT_DOTPATH/Brewfile" ] || ! grep -q -- '--profile' "$DEFAULT_DOTPATH/install.sh" 2>/dev/null; then
            echo "${DEFAULT_DOTPATH} は既にあるが、古いか不完全で、この手順では使えない。" >&2
            echo "中身を確かめて最新にしてから（git -C \"$DEFAULT_DOTPATH\" pull など）、その中の install.sh を流す。" >&2
            exit 1
        fi
    else
        if ! git --version >/dev/null 2>&1; then
            if [ "$RUN_BREW" -eq 0 ]; then
                echo "git が無い。先に git を入れるか、--no-brew を外して流す。" >&2
                exit 1
            fi
            ensure_brew
        fi
        run mkdir -p "$(dirname "$DEFAULT_DOTPATH")"
        run git clone "$REPO_URL" "$DEFAULT_DOTPATH"
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "  (dry-run) $DEFAULT_DOTPATH/install.sh を実行"
        exit 0
    fi
    args=()
    [ -n "$PROFILE" ] && args+=(--profile "$PROFILE")
    [ "$RUN_BREW" -eq 0 ] && args+=(--no-brew)
    exec "$DEFAULT_DOTPATH/install.sh" ${args[@]+"${args[@]}"}
fi
DOTPATH="$SCRIPT_DIR"

# プロファイルは引数、前回張ったリンク、既定値（macbook）の順に決める
if [ -z "$PROFILE" ] && [ -L "$PROFILE_LINK" ]; then
    previous="$(readlink "$PROFILE_LINK")"
    case "$previous" in
        "$DOTPATH"/zsh/*.zsh) PROFILE="$(basename "$previous" .zsh)" ;;
    esac
fi
PROFILE="${PROFILE:-macbook}"
case "$PROFILE" in
    macbook|server) ;;
    *) echo "プロファイルは macbook か server: $PROFILE" >&2; exit 2 ;;
esac

echo "dotfiles: $DOTPATH"
echo "profile:  $PROFILE"

# 退避先は、最初に必要になったときに、この実行だけのディレクトリとして作る
ensure_backup_dir() {
    [ -n "$BACKUP_DIR" ] && return 0
    local stamp
    stamp="$(date +%Y%m%d-%H%M%S)"
    if [ "$DRY_RUN" -eq 1 ]; then
        BACKUP_DIR="$BACKUP_ROOT/$stamp-XXXXXX"
    else
        mkdir -p "$BACKUP_ROOT"
        BACKUP_DIR="$(mktemp -d "$BACKUP_ROOT/$stamp-XXXXXX")"
    fi
}

# 退避してからリンクを張るまでの間に中断されたら、退避したものを元の場所へ戻す
PENDING_BAK=""
PENDING_DST=""
restore_pending() {
    if [ -n "$PENDING_BAK" ] && [ ! -e "$PENDING_DST" ] && [ ! -L "$PENDING_DST" ]; then
        mv "$PENDING_BAK" "$PENDING_DST" && echo "中断されたので元に戻した: $PENDING_DST" >&2
    fi
    PENDING_BAK=""
    PENDING_DST=""
}
trap 'status=$?; restore_pending; exit $status' EXIT

# src を dst にリンクする。既にあるものは、ファイルでもリンクでも消さずに退避する
link() {
    local src="$1" dst="$2"
    if [ ! -e "$src" ]; then
        fail "リンク元が無い: $src"
        return 0
    fi
    if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
        echo "✓ $dst"
        return 0
    fi
    # リポジトリをホームに置いている場合など、既に同じ実体なら動かさない
    if [ -e "$dst" ] && [ "$src" -ef "$dst" ]; then
        echo "✓ ${dst}（リンク元と同じ実体なので、そのままにした）"
        return 0
    fi

    local bak=""
    if [ -e "$dst" ] || [ -L "$dst" ]; then
        ensure_backup_dir
        bak="$BACKUP_DIR/${dst#"$HOME"/}"
        echo "→ 退避: $dst → $bak"
        run mkdir -p "$(dirname "$bak")"
        if [ "$DRY_RUN" -eq 0 ]; then
            PENDING_BAK="$bak"
            PENDING_DST="$dst"
        fi
        run mv "$dst" "$bak"
    fi
    run mkdir -p "$(dirname "$dst")"
    if run ln -s "$src" "$dst"; then
        PENDING_BAK=""
        PENDING_DST=""
        echo "+ $dst → $src"
    else
        restore_pending
        fail "リンクを張れなかった: $dst"
    fi
}

echo ""
echo "=== パッケージ ==="
if [ "$RUN_BREW" -eq 1 ]; then
    ensure_brew
    # 流し直したときに、入っているものを勝手に更新しない
    export HOMEBREW_BUNDLE_NO_UPGRADE=1
    for brewfile in "$DOTPATH/Brewfile" "$DOTPATH/Brewfile.$PROFILE"; do
        [ -f "$brewfile" ] || continue
        if ! run "$BREW" bundle --file="$brewfile"; then
            fail "入らなかったパッケージがある: ${brewfile}（brew bundle check --verbose --file=\"$brewfile\" で確認。手で入れたアプリと重なった cask もここに出る）"
        fi
    done
else
    echo "飛ばした（--no-brew）"
fi

echo ""
echo "=== シェルと Git ==="
for f in .zshrc .zimrc .tachibanayu24.zsh-theme .gitconfig; do
    link "$DOTPATH/$f" "$HOME/$f"
done
# 機械の種類ごとの設定。.zshrc がここを読む。次回のプロファイルもこのリンクから決まる
link "$DOTPATH/zsh/$PROFILE.zsh" "$PROFILE_LINK"

echo ""
echo "=== エディタ ==="
link "$DOTPATH/nvim" "$HOME/.config/nvim"

if [ "$PROFILE" = "macbook" ]; then
    echo ""
    echo "=== 画面のある機械向け ==="
    link "$DOTPATH/ghostty" "$HOME/.config/ghostty"
    link "$DOTPATH/karabiner/karabiner.json" "$HOME/.config/karabiner/karabiner.json"

    VSCODE_USER_DIR="$HOME/Library/Application Support/Code/User"
    if [ -d "$VSCODE_USER_DIR" ]; then
        link "$DOTPATH/vscode/settings.json" "$VSCODE_USER_DIR/settings.json"
    else
        echo "VSCode の設定ディレクトリが無いので飛ばした（VSCode を一度起動してから流し直す）"
    fi

    if command -v code >/dev/null 2>&1; then
        if [ "$DRY_RUN" -eq 1 ]; then
            # code コマンドは一覧を出すだけでも設定ディレクトリを作るので、呼ばない
            echo "  (dry-run) vscode/extensions.txt のうち、入っていない VSCode 拡張を入れる"
        else
            installed="$(code --list-extensions 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
            extensions_failed=0
            while IFS= read -r extension; do
                case "$extension" in ''|'#'*) continue ;; esac
                ext_lower="$(echo "$extension" | tr '[:upper:]' '[:lower:]')"
                if echo "$installed" | grep -qx "$ext_lower"; then
                    continue
                fi
                echo "+ VSCode 拡張: $extension"
                if ! code --install-extension "$extension"; then
                    fail "VSCode 拡張を入れられなかった: $extension"
                    extensions_failed=1
                fi
            done < "$DOTPATH/vscode/extensions.txt"
            [ "$extensions_failed" -eq 0 ] && echo "✓ VSCode 拡張"
        fi
    fi
fi

echo ""
if [ -n "$BACKUP_DIR" ]; then
    echo "退避したファイル: $BACKUP_DIR"
fi
if [ -n "$FAILURES" ]; then
    echo "終わったが、失敗したものがある。" >&2
    printf '%s' "$FAILURES" >&2
    exit 1
fi
echo "完了。シェルを開き直すか、exec \$SHELL -l で反映される。"
