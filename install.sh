#!/bin/bash
# dotfiles のセットアップ。何度流しても同じ結果になる。途中で質問しない。
#
#   ./install.sh                     前回と同じプロファイル（初回は macbook）
#   ./install.sh --profile server    画面のない常駐機向け
#   ./install.sh --no-brew           Homebrew とパッケージの導入を飛ばす
#   ./install.sh --dry-run           何をするかだけ表示する
#
# リポジトリを取得する前の新しい Mac では、次の 1 行で始められる。
#   curl -fsSL https://raw.githubusercontent.com/tachibanayu24/.dotfiles/master/install.sh | bash -s -- --profile macbook
set -euo pipefail

REPO_URL="https://github.com/tachibanayu24/.dotfiles.git"
DEFAULT_DOTPATH="$HOME/Workspace/tachibanayu24/.dotfiles"
STATE_DIR="$HOME/.config/dotfiles"
BACKUP_DIR="$HOME/.dotfiles-backup/$(date +%Y%m%d-%H%M%S)"

PROFILE=""
RUN_BREW=1
DRY_RUN=0

usage() {
    sed -n '2,10p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//'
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

find_brew() {
    if command -v brew >/dev/null 2>&1; then
        command -v brew
    elif [ -x /opt/homebrew/bin/brew ]; then
        echo /opt/homebrew/bin/brew
    elif [ -x /usr/local/bin/brew ]; then
        echo /usr/local/bin/brew
    fi
}

ensure_brew() {
    BREW="$(find_brew)"
    if [ -z "$BREW" ]; then
        echo "Homebrew を入れる"
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "  (dry-run) Homebrew の公式インストーラーを実行"
            return 0
        fi
        NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
        BREW="$(find_brew)"
        [ -n "$BREW" ] || { echo "Homebrew の導入に失敗した" >&2; exit 1; }
    fi
    eval "$("$BREW" shellenv)"
}

# このスクリプトがリポジトリの中から呼ばれていなければ、取得してから実行し直す
SCRIPT_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
if [ -z "$SCRIPT_DIR" ] || [ ! -f "$SCRIPT_DIR/Brewfile" ]; then
    echo "=== リポジトリを取得する ==="
    if ! command -v git >/dev/null 2>&1 || ! git --version >/dev/null 2>&1; then
        ensure_brew
    fi
    if [ ! -d "$DEFAULT_DOTPATH/.git" ]; then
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

# プロファイルは引数、前回の記録、既定値（macbook）の順に決める
if [ -z "$PROFILE" ] && [ -f "$STATE_DIR/profile" ]; then
    PROFILE="$(cat "$STATE_DIR/profile")"
fi
PROFILE="${PROFILE:-macbook}"
case "$PROFILE" in
    macbook|server) ;;
    *) echo "プロファイルは macbook か server: $PROFILE" >&2; exit 2 ;;
esac

echo "dotfiles: $DOTPATH"
echo "profile:  $PROFILE"

# src を dst にリンクする。既にあるファイルは消さずに退避する
link() {
    local src="$1" dst="$2"
    if [ ! -e "$src" ]; then
        echo "! リンク元が無い: $src" >&2
        return 1
    fi
    if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
        echo "✓ $dst"
        return 0
    fi
    if [ -L "$dst" ]; then
        # 別の場所を指すリンクは、指す先に触れずに張り替える
        run rm "$dst"
    elif [ -e "$dst" ]; then
        local rel="${dst#"$HOME"/}"
        local bak="$BACKUP_DIR/$rel"
        echo "→ 退避: $dst → $bak"
        run mkdir -p "$(dirname "$bak")"
        run mv "$dst" "$bak"
    fi
    run mkdir -p "$(dirname "$dst")"
    run ln -s "$src" "$dst"
    echo "+ $dst → $src"
}

echo ""
echo "=== パッケージ ==="
if [ "$RUN_BREW" -eq 1 ]; then
    ensure_brew
    # 手で入れたアプリと重なると brew bundle は失敗を返すが、設定の反映は続ける
    for brewfile in "$DOTPATH/Brewfile" "$DOTPATH/Brewfile.$PROFILE"; do
        [ -f "$brewfile" ] || continue
        run "$BREW" bundle --file="$brewfile" || echo "! 入らなかったものがある: $brewfile（brew bundle check --verbose --file=$brewfile で確認）" >&2
    done
else
    echo "飛ばした（--no-brew）"
fi

echo ""
echo "=== シェルと Git ==="
for f in .zshrc .zimrc .tachibanayu24.zsh-theme .gitconfig; do
    link "$DOTPATH/$f" "$HOME/$f"
done
# 機械の種類ごとの設定。.zshrc がここを読む
link "$DOTPATH/zsh/$PROFILE.zsh" "$STATE_DIR/profile.zsh"
if [ "$DRY_RUN" -eq 0 ]; then
    mkdir -p "$STATE_DIR"
    echo "$PROFILE" > "$STATE_DIR/profile"
fi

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
        installed="$(code --list-extensions 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        while IFS= read -r extension; do
            case "$extension" in ''|'#'*) continue ;; esac
            ext_lower="$(echo "$extension" | tr '[:upper:]' '[:lower:]')"
            if echo "$installed" | grep -qx "$ext_lower"; then
                continue
            fi
            echo "+ VSCode 拡張: $extension"
            run code --install-extension "$extension" || echo "! 入れられなかった: $extension" >&2
        done < "$DOTPATH/vscode/extensions.txt"
        echo "✓ VSCode 拡張"
    fi
fi

echo ""
echo "完了。シェルを開き直すか、exec \$SHELL -l で反映される。"
if [ -d "$BACKUP_DIR" ]; then
    echo "退避したファイル: $BACKUP_DIR"
fi
