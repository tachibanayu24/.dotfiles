#!/bin/bash
# dotfiles のセットアップ。何度流しても同じ結果になる。途中で質問しない。
set -euo pipefail

REPO_URL="https://github.com/tachibanayu24/.dotfiles.git"
DEFAULT_DOTPATH="$HOME/Workspace/tachibanayu24/.dotfiles"
BACKUP_ROOT="$HOME/.dotfiles-backup"

HEADLESS=0
RUN_BREW=1
DRY_RUN=0
CHECK=0
BACKUP_DIR=""
FAILURES=""

usage() {
    cat <<'USAGE'
dotfiles のセットアップ。何度流しても同じ結果になる。途中で質問しない。

  ./install.sh                     すべて入れる
  ./install.sh --headless          画面のないマシン向け。GUI アプリとその設定を入れない
  ./install.sh --no-brew           Homebrew とパッケージの導入を飛ばす
  ./install.sh --dry-run           何をするかだけ表示する
  ./install.sh --check             何も変えずに、リンクがリポジトリを指しているかを調べる

リポジトリを取得する前の新しい Mac では、次の 1 行で始められる。
  curl -fsSL https://raw.githubusercontent.com/tachibanayu24/.dotfiles/master/install.sh | bash
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --headless) HEADLESS=1; shift ;;
        --no-brew) RUN_BREW=0; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --check) CHECK=1; RUN_BREW=0; shift ;;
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
        # 既にあるものは書き換えない。このスクリプトと同じ使い方ができるバージョンかだけ確かめる
        if [ ! -f "$DEFAULT_DOTPATH/Brewfile" ] || ! grep -q -- '--headless' "$DEFAULT_DOTPATH/install.sh" 2>/dev/null; then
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
    [ "$HEADLESS" -eq 1 ] && args+=(--headless)
    [ "$RUN_BREW" -eq 0 ] && args+=(--no-brew)
    [ "$CHECK" -eq 1 ] && args+=(--check)
    exec "$DEFAULT_DOTPATH/install.sh" ${args[@]+"${args[@]}"}
fi
DOTPATH="$SCRIPT_DIR"

echo "dotfiles: $DOTPATH"
[ "$HEADLESS" -eq 1 ] && echo "headless: GUI アプリとその設定は入れない"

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

    # --check は調べるだけ。アプリがリンクを実ファイルに置き換えると、ここで見つかる
    if [ "$CHECK" -eq 1 ]; then
        if [ -L "$dst" ]; then
            fail "別の場所を指すリンク: $dst -> $(readlink "$dst")"
        elif [ -e "$dst" ]; then
            fail "リンクではなく実ファイルになっている: ${dst}（変更があればリポジトリに取り込んでから install.sh を流す）"
        else
            fail "リンクが無い: $dst"
        fi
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

# cmux は、再開コマンドの承認（マシンごとのもの）を書くときに、リンクを実ファイルに置き換える。
# リンクに戻すと承認が消えるので、承認があるあいだは実ファイルのまま、ほかの設定だけをリポジトリに合わせる
link_cmux_config() {
    local src="$DOTPATH/cmux/cmux.json" dst="$HOME/.config/cmux/cmux.json" merge="$DOTPATH/cmux/merge-config.py" state bak
    if [ -L "$dst" ] || [ ! -f "$dst" ] || [ "$src" -ef "$dst" ]; then
        link "$src" "$dst"
        return 0
    fi
    state="$(/usr/bin/python3 "$merge" state "$src" "$dst")" || {
        fail "cmux の設定を読めなかった: $dst"
        return 0
    }
    case "$state" in
        link) link "$src" "$dst" ;;
        same) echo "✓ ${dst}（cmux が記録した承認があるので、リンクにしない）" ;;
        merge)
            if [ "$CHECK" -eq 1 ]; then
                fail "リポジトリの設定と違う: $dst"
                return 0
            fi
            ensure_backup_dir
            bak="$BACKUP_DIR/${dst#"$HOME"/}"
            echo "→ 退避: $dst → $bak"
            run mkdir -p "$(dirname "$bak")"
            run cp -p "$dst" "$bak" || { fail "退避できなかった: $dst"; return 0; }
            run /usr/bin/python3 "$merge" write "$src" "$dst" || { fail "cmux の設定を書けなかった: $dst"; return 0; }
            echo "+ ${dst}（cmux が記録した承認を引き継いだ）"
            ;;
    esac
}

# Docker Desktop の VM に渡すメモリ（MiB）。実メモリの半分で、上限は 16 GiB
docker_memory_mib() {
    local mib=$(($(sysctl -n hw.memsize) / 1024 / 1024 / 2))
    [ "$mib" -le 16384 ] || mib=16384
    echo "$mib"
}

# Docker Desktop の VM のメモリを決める。既定は実メモリが多くても 8 GB で、コンテナを並べると足りなくなる。
# 入れるのは、まだ決まっていないときだけ（画面や手で決めた値は変えない）
set_docker_memory() {
    local settings="$HOME/Library/Group Containers/group.com.docker/settings-store.json" current want
    if [ ! -f "$settings" ]; then
        echo "Docker Desktop の設定が無いので飛ばした（Docker Desktop を一度起動してから流し直す）"
        return 0
    fi
    current="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("MemoryMiB", ""))' "$settings")" || {
        fail "Docker Desktop の設定を読めなかった: $settings"
        return 0
    }
    if [ -n "$current" ]; then
        echo "✓ Docker Desktop のメモリ（${current} MiB）"
        return 0
    fi
    want="$(docker_memory_mib)"
    # 動いているあいだに書いても効かず、終了するときに書き戻されうる。止めるとコンテナも止まるので、ここでは止めない
    if pgrep -qf com.docker.backend; then
        fail "Docker Desktop のメモリが既定のまま（動いているあいだは書き換えない。Docker Desktop を終了してから流し直すと ${want} MiB になる）"
        return 0
    fi
    run python3 -c '
import json, os, sys
path, want = sys.argv[1], int(sys.argv[2])
with open(path) as f:
    settings = json.load(f)
settings["MemoryMiB"] = want
tmp = path + ".dotfiles"
with open(tmp, "w") as f:
    json.dump(settings, f, indent=2)
    f.write("\n")
os.replace(tmp, path)
' "$settings" "$want"
    echo "+ Docker Desktop のメモリ: ${want} MiB（次に起動したときから効く）"
}

# Codex の設定のうち、どのマシンでもそろえるもの。config.toml は Codex 自身が書き換え、このマシンだけのパスや
# 接続先も入るので、リンクせずに、無い項目だけを足す（手で決めた値は変えない）
# モデルと推論の強さは、マシンによって結果が変わらないようにそろえる（無いと、そのマシンの Codex の既定になる）
CODEX_DEFAULTS=(
    'project_doc_fallback_filenames = ["CLAUDE.md"]'
    'model = "gpt-6.3-astra"'
    'model_reasoning_effort = "medium"'
    'personality = "pragmatic"'
)
set_codex_config() {
    local line
    for line in "${CODEX_DEFAULTS[@]}"; do
        set_codex_line "$line"
    done
}
set_codex_line() {
    local config="$HOME/.codex/config.toml" line="$1" key="${1%% =*}"
    # 最初の表（[...]）より前にある行だけが、全体の設定になる
    if [ -f "$config" ] && sed '/^[[:space:]]*\[/,$d' "$config" | grep -q "^[[:space:]]*${key}[[:space:]]*="; then
        echo "✓ Codex の設定: $key"
        return 0
    fi
    if [ "$CHECK" -eq 1 ]; then
        fail "Codex の設定に項目が無い: ${key}（${config}）"
        return 0
    fi
    run /usr/bin/python3 -c '
import os, sys, tempfile
path, line = os.path.realpath(sys.argv[1]), sys.argv[2]
os.makedirs(os.path.dirname(path), exist_ok=True)
old, mode = "", 0o600
if os.path.exists(path):
    mode = os.stat(path).st_mode & 0o777
    with open(path, encoding="utf-8") as f:
        old = f.read()
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".config.toml.")
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write(line + "\n" + old)
os.chmod(tmp, mode)
os.replace(tmp, path)
' "$config" "$line" || { fail "Codex の設定を書けなかった: $config"; return 0; }
    echo "+ Codex の設定: $line"
}

echo ""
echo "=== パッケージ ==="
if [ "$RUN_BREW" -eq 1 ]; then
    ensure_brew
    # 流し直したときに、入っているものを勝手に更新しない
    export HOMEBREW_BUNDLE_NO_UPGRADE=1
    brewfiles=("$DOTPATH/Brewfile")
    [ "$HEADLESS" -eq 0 ] && brewfiles+=("$DOTPATH/Brewfile.desktop")
    for brewfile in "${brewfiles[@]}"; do
        if ! run "$BREW" bundle --file="$brewfile"; then
            fail "入らなかったパッケージがある: ${brewfile}（brew bundle check --verbose --file=\"$brewfile\" で確認。手で入れたアプリと重なった cask もここに出る）"
        fi
    done
elif [ "$CHECK" -eq 1 ]; then
    echo "調べない（--check が見るのはリンクだけ）"
else
    echo "飛ばした（--no-brew）"
fi

echo ""
echo "=== シェルと Git ==="
for f in .zshrc .zimrc .tachibanayu24.zsh-theme .gitconfig; do
    link "$DOTPATH/$f" "$HOME/$f"
done

echo ""
echo "=== エディタ ==="
link "$DOTPATH/nvim" "$HOME/.config/nvim"

echo ""
echo "=== エージェントへの指示 ==="
# 原本は agents/AGENTS.md の 1 つ。各エージェントが読む場所からリンクする
link "$DOTPATH/agents/AGENTS.md" "$HOME/.claude/CLAUDE.md"
link "$DOTPATH/agents/AGENTS.md" "$HOME/.codex/AGENTS.md"
link "$DOTPATH/agents/AGENTS.md" "$HOME/.gemini/GEMINI.md"

echo ""
echo "=== エージェントが使うコマンド ==="
# ファイルを本人の画面で開く。別のマシンで動いているときは、本人の cmux に出す
link "$DOTPATH/remote/show" "$HOME/.local/bin/show"
# 動いているセッションを書き留める。再起動のあとに開き直すため（Claude Code のフックが呼ぶ）
link "$DOTPATH/remote/agent-sessions" "$HOME/.local/bin/agent-sessions"
link "$DOTPATH/remote/tidy" "$HOME/.local/bin/remote-tidy"

echo "=== Claude Code の設定 ==="
link "$DOTPATH/claude/settings.json" "$HOME/.claude/settings.json"
link "$DOTPATH/claude/statusline.sh" "$HOME/.claude/statusline.sh"
link "$DOTPATH/claude/hooks/rm-rewrite.mjs" "$HOME/.claude/hooks/rm-rewrite.mjs"
link "$DOTPATH/claude/hooks/chrome-profile.mjs" "$HOME/.claude/hooks/chrome-profile.mjs"

echo ""
echo "=== Codex の設定 ==="
link "$DOTPATH/codex/hooks.json" "$HOME/.codex/hooks.json"
set_codex_config

echo ""
echo "=== 自作のスキル ==="
# ほかの手段で入れたスキルと並ぶので、ディレクトリごとに張る。~/.agents/skills は Codex が読む
for skill in "$DOTPATH"/agents/skills/*/; do
    [ -d "$skill" ] || continue
    link "${skill%/}" "$HOME/.claude/skills/$(basename "$skill")"
    link "${skill%/}" "$HOME/.agents/skills/$(basename "$skill")"
done

if [ "$HEADLESS" -eq 0 ]; then
    echo ""
    echo "=== 画面のあるマシン向け ==="
    link "$DOTPATH/ghostty" "$HOME/.config/ghostty"
    # cmux は端末の見た目とキーを ghostty/config から読む。ここで張るのは cmux だけの設定
    link_cmux_config
    link "$DOTPATH/cmux/dock.json" "$HOME/.config/cmux/dock.json"
    # ドックの端末を開く部品。dock.json が呼ぶ
    link "$DOTPATH/cmux/dock-control" "$HOME/.config/cmux/dock-control"
    # 左のサイドバー。張っただけでは切り替わらない。使うときは cmux sidebar select fleet
    link "$DOTPATH/cmux/sidebars/fleet.js" "$HOME/.config/cmux/sidebars/fleet.js"
    # サイドバーにマシンの状態を渡す常駐。cmux の中で開いたシェルが起こす（.zshrc）
    link "$DOTPATH/cmux/sidebar-feed.py" "$HOME/.config/cmux/sidebar-feed.py"
    # スクショと Downloads を、別のマシンへ写し続ける常駐。端末のシェルが起こす（.zshrc）
    link "$DOTPATH/remote/mirror.py" "$HOME/.config/remote/mirror.py"
    link "$DOTPATH/karabiner/karabiner.json" "$HOME/.config/karabiner/karabiner.json"

    VSCODE_USER_DIR="$HOME/Library/Application Support/Code/User"
    if [ -d "$VSCODE_USER_DIR" ]; then
        link "$DOTPATH/vscode/settings.json" "$VSCODE_USER_DIR/settings.json"
    else
        echo "VSCode の設定ディレクトリが無いので飛ばした（VSCode を一度起動してから流し直す）"
    fi

    if [ "$CHECK" -eq 0 ] && command -v code >/dev/null 2>&1; then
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

    [ "$CHECK" -eq 1 ] || set_docker_memory
fi

echo ""
if [ -n "$BACKUP_DIR" ]; then
    echo "退避したファイル: $BACKUP_DIR"
fi
if [ -n "$FAILURES" ]; then
    if [ "$CHECK" -eq 1 ]; then
        echo "リポジトリと食い違っているものがある。" >&2
    else
        echo "終わったが、失敗したものがある。" >&2
    fi
    printf '%s' "$FAILURES" >&2
    exit 1
fi
if [ "$CHECK" -eq 1 ]; then
    echo "すべてリポジトリを指している。"
    exit 0
fi
echo "完了。シェルを開き直すか、exec \$SHELL -l で反映される。"
