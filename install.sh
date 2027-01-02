#!/bin/bash
# dotfiles のセットアップ。何度実行しても同じ結果になる。途中で質問しない。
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
dotfiles のセットアップを実行します。何度実行しても同じ結果になります。途中で質問しません。

  ./install.sh                     すべてインストールする
  ./install.sh --headless          画面のないマシン向け。GUI アプリとその設定をインストールしない
  ./install.sh --no-brew           Homebrew とパッケージのインストールをスキップする
  ./install.sh --dry-run           実行内容を表示するだけで、何も変更しない
  ./install.sh --check             何も変更せずに、リンクと設定と cmux-tui のフィルターを確認する

リポジトリを取得する前の新しい Mac では、次の 1 行で開始できます。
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
        *) echo "不明な引数です: $1" >&2; usage >&2; exit 2 ;;
    esac
done

run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "  (dry-run) $*"
    else
        "$@"
    fi
}

# 失敗を記録して処理を続ける。最後にまとめて表示し、終了コードに反映する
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
        echo "Homebrew をインストールします（管理者のパスワードを求められることがあります）"
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "  (dry-run) Homebrew の公式インストーラーを実行"
            BREW="brew"
            return 0
        fi
        # ダウンロードが途中で切れたスクリプトを実行しないよう、取得が完了してから実行する
        local installer
        installer="$(mktemp)"
        if ! curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh -o "$installer"; then
            rm -f "$installer"
            echo "Homebrew のインストーラーを取得できませんでした" >&2
            exit 1
        fi
        NONINTERACTIVE=1 /bin/bash "$installer"
        rm -f "$installer"
        BREW="$(find_brew)"
        [ -n "$BREW" ] || { echo "Homebrew のインストールに失敗しました" >&2; exit 1; }
    fi
    local shellenv
    shellenv="$("$BREW" shellenv)"
    eval "$shellenv"
}

# このスクリプトがリポジトリの中から実行されていなければ、リポジトリを取得してからその中の install.sh を実行する
SCRIPT_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
if [ -z "$SCRIPT_DIR" ] || [ ! -f "$SCRIPT_DIR/Brewfile" ]; then
    # --check は何も変更しないので、リポジトリが無ければ取得せずに終了する
    if [ "$CHECK" -eq 1 ] && [ ! -e "$DEFAULT_DOTPATH" ]; then
        echo "リポジトリがありません: ${DEFAULT_DOTPATH}（--check を付けずに実行すると取得します）" >&2
        exit 1
    fi
    echo "=== リポジトリの取得 ==="
    if [ -e "$DEFAULT_DOTPATH" ]; then
        # 既にあるリポジトリは書き換えない。このスクリプトと同じ使い方ができるバージョンかどうかだけを確認する
        if [ ! -f "$DEFAULT_DOTPATH/Brewfile" ] || ! grep -q -- '--headless' "$DEFAULT_DOTPATH/install.sh" 2>/dev/null; then
            echo "${DEFAULT_DOTPATH} は既にありますが、古いか不完全なため、この手順では使えません。" >&2
            echo "内容を確認して最新の状態に更新してから（git -C \"$DEFAULT_DOTPATH\" pull など）、その中の install.sh を実行してください。" >&2
            exit 1
        fi
    else
        if ! git --version >/dev/null 2>&1; then
            if [ "$RUN_BREW" -eq 0 ]; then
                echo "git が見つかりません。先に git をインストールするか、--no-brew を付けずに実行してください。" >&2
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
[ "$HEADLESS" -eq 1 ] && echo "headless: GUI アプリとその設定はインストールしません"

# 退避先は、最初に必要になったときに、今回の実行専用のディレクトリとして作成する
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

# 退避してからリンクを作成するまでの間に中断されたら、退避したファイルを元の場所へ戻す
PENDING_BAK=""
PENDING_DST=""
restore_pending() {
    if [ -n "$PENDING_BAK" ] && [ ! -e "$PENDING_DST" ] && [ ! -L "$PENDING_DST" ]; then
        mv "$PENDING_BAK" "$PENDING_DST" && echo "処理が中断されたため、元のファイルを戻しました: $PENDING_DST" >&2
    fi
    PENDING_BAK=""
    PENDING_DST=""
}
trap 'status=$?; restore_pending; exit $status' EXIT

# src を dst にリンクする。dst が既にあれば、ファイルでもリンクでも削除せずに退避する
link() {
    local src="$1" dst="$2"
    if [ ! -e "$src" ]; then
        fail "リンク元がありません: $src"
        return 0
    fi
    if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
        echo "✓ $dst"
        return 0
    fi
    # リポジトリをホームディレクトリに配置している場合など、src と dst が既に同じ実体なら変更しない
    if [ -e "$dst" ] && [ "$src" -ef "$dst" ]; then
        echo "✓ ${dst}（リンク元と同じ実体のため、変更していません）"
        return 0
    fi

    # --check は確認するだけで変更しない。アプリがリンクを実ファイルに置き換えていれば、ここで検出する
    if [ "$CHECK" -eq 1 ]; then
        if [ -L "$dst" ]; then
            fail "リンクが別の場所を指しています: $dst -> $(readlink "$dst")"
        elif [ -e "$dst" ]; then
            fail "リンクではなく実ファイルになっています: ${dst}（変更があればリポジトリに取り込んでから install.sh を実行してください）"
        else
            fail "リンクがありません: $dst"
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
        fail "リンクを作成できませんでした: $dst"
    fi
}

# cmux は、再開コマンドの承認（マシンごとの設定）を書き込むときに、リンクを実ファイルに置き換える。
# リンクに戻すと承認が失われるので、承認があるあいだは実ファイルのままにし、ほかの設定だけをリポジトリに合わせる
link_cmux_config() {
    local src="$DOTPATH/cmux/cmux.json" dst="$HOME/.config/cmux/cmux.json" merge="$DOTPATH/cmux/merge-config.py" state bak
    if [ -L "$dst" ] || [ ! -f "$dst" ] || [ "$src" -ef "$dst" ]; then
        link "$src" "$dst"
        return 0
    fi
    state="$(/usr/bin/python3 "$merge" state "$src" "$dst")" || {
        fail "cmux の設定を読み込めませんでした: $dst"
        return 0
    }
    case "$state" in
        link) link "$src" "$dst" ;;
        same) echo "✓ ${dst}（cmux が記録した承認があるため、リンクにしません）" ;;
        merge)
            if [ "$CHECK" -eq 1 ]; then
                fail "リポジトリの設定と異なります: $dst"
                return 0
            fi
            ensure_backup_dir
            bak="$BACKUP_DIR/${dst#"$HOME"/}"
            echo "→ 退避: $dst → $bak"
            run mkdir -p "$(dirname "$bak")"
            run cp -p "$dst" "$bak" || { fail "退避できませんでした: $dst"; return 0; }
            run /usr/bin/python3 "$merge" write "$src" "$dst" || { fail "cmux の設定を書き込めませんでした: $dst"; return 0; }
            echo "+ ${dst}（cmux が記録した承認を引き継ぎました）"
            ;;
    esac
}

# cmux-tui が同じパスに書き込んでもリポジトリの原本を壊さないように、フィルターはコピーする。
install_cmux_hook() {
    local src="$DOTPATH/cmux/cmux-tui-hook" dst="${CMUX_TUI_HOOK:-${XDG_DATA_HOME:-$HOME/.local/share}/cmux-tui/bin/cmux-tui-hook}"
    local real="$dst.real" marker="# dotfiles: cmux-tui-hook-filter" save="" bak="" tmp
    [ -e "$dst" ] || [ -L "$dst" ] || [ -e "$real" ] || return 0
    if [ ! -f "$dst" ] || [ -L "$dst" ] || [ -L "$real" ] || { [ -e "$real" ] && [ ! -f "$real" ]; }; then
        fail "cmux-tui のフックと退避先を確認してください: ${dst}、$real"
        return 0
    fi
    if grep -Fqx "$marker" "$dst"; then
        if [ ! -x "$real" ] || grep -Fqx "$marker" "$real"; then
            fail "元の cmux-tui のフックを実行できません: $real"
            return 0
        fi
        if [ -x "$dst" ] && cmp -s "$src" "$dst"; then
            echo "✓ $dst"
            return 0
        fi
        save="$dst"  # 古いフィルターだけを更新する
    elif [ ! -x "$dst" ]; then
        fail "cmux-tui のフックを実行できません: $dst"
        return 0
    elif [ -f "$real" ]; then
        save="$real"  # cmux-tui がフックを書き直したので、以前の原本を退避する
    fi
    if [ "$CHECK" -eq 1 ]; then
        fail "cmux-tui のフィルターを再配置してください: $dst"
        return 0
    fi
    if [ -n "$save" ]; then
        ensure_backup_dir
        bak="$BACKUP_DIR/cmux-tui/$(basename "$save")"
        run mkdir -p "$(dirname "$bak")"
        run cp -p "$save" "$bak" || { fail "退避できませんでした: $save"; return 0; }
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "  (dry-run) 元のフックを $real に残してフィルターを配置します: $dst"
        return 0
    fi
    # 両方のコピーが終わるまで実行中のフックに触れない。先に .real を用意してから入口を切り替える。
    tmp="$(mktemp -d "$dst.XXXXXX")"
    if cp -p "$src" "$tmp/filter" && [ -x "$tmp/filter" ] &&
        { [ "$save" = "$dst" ] || { cp -p "$dst" "$tmp/real" && mv "$tmp/real" "$real"; }; } &&
        mv "$tmp/filter" "$dst"; then
        echo "+ $dst"
    else
        if [ "$save" = "$real" ]; then cp -p "$bak" "$real"; fi
        fail "cmux-tui のフィルターを配置できませんでした: $dst"
    fi
    rm -f "$tmp/filter" "$tmp/real"
    rmdir "$tmp"
}

# Antigravity のフックの設定には、cmux も自分の定義を書き込む。リンクにすると失われるので、リポジトリの定義だけを混ぜ込む
set_antigravity_hooks() {
    local src="$DOTPATH/antigravity/hooks.json" dst="$HOME/.gemini/config/hooks.json" merge="$DOTPATH/antigravity/merge-hooks.py" state bak
    # 設定がまだ無いときは、読み込まずに書き込む（dry-run で、python3 がホームにキャッシュを作らないように）
    if [ ! -f "$dst" ]; then
        state=merge
    else
        state="$(/usr/bin/python3 "$merge" state "$src" "$dst")" || {
            fail "Antigravity のフックの設定を読み込めませんでした: $dst"
            return 0
        }
    fi
    if [ "$state" = same ]; then
        echo "✓ $dst"
        return 0
    fi
    if [ "$CHECK" -eq 1 ]; then
        fail "リポジトリのフックの定義と異なります: $dst"
        return 0
    fi
    # リンク（切れているものも）は、リンクのまま退避する。書き込むと実ファイルに置き換わる
    if [ -f "$dst" ] || [ -L "$dst" ]; then
        ensure_backup_dir
        bak="$BACKUP_DIR/${dst#"$HOME"/}"
        echo "→ 退避: $dst → $bak"
        run mkdir -p "$(dirname "$bak")"
        run cp -pP "$dst" "$bak" || { fail "退避できませんでした: $dst"; return 0; }
    fi
    run /usr/bin/python3 "$merge" write "$src" "$dst" || { fail "Antigravity のフックの設定を書き込めませんでした: $dst"; return 0; }
    echo "+ ${dst}（ほかのツールの定義は残しました）"
}

# Docker Desktop の VM に割り当てるメモリ（MiB）。実メモリの半分で、上限は 16 GiB
docker_memory_mib() {
    local mib=$(($(sysctl -n hw.memsize) / 1024 / 1024 / 2))
    [ "$mib" -le 16384 ] || mib=16384
    echo "$mib"
}

# Docker Desktop の VM のメモリを設定する。既定値は実メモリが多くても 8 GB で、複数のコンテナを実行すると不足する。
# 設定するのは、値が未設定のときだけ（画面や手動で設定した値は変更しない）
set_docker_memory() {
    local settings="$HOME/Library/Group Containers/group.com.docker/settings-store.json" current want
    if [ ! -f "$settings" ]; then
        echo "Docker Desktop の設定ファイルが無いため、メモリの設定をスキップしました（Docker Desktop を一度起動してから再実行してください）"
        return 0
    fi
    current="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("MemoryMiB", ""))' "$settings")" || {
        fail "Docker Desktop の設定を読み込めませんでした: $settings"
        return 0
    }
    if [ -n "$current" ]; then
        echo "✓ Docker Desktop のメモリ（${current} MiB）"
        return 0
    fi
    want="$(docker_memory_mib)"
    # Docker Desktop の起動中に書き込んでも反映されず、終了時に元の値へ書き戻される可能性がある。終了させるとコンテナも停止するので、ここでは終了させない
    if pgrep -qf com.docker.backend; then
        fail "Docker Desktop のメモリが既定値のままです（起動中は設定を書き換えません。Docker Desktop を終了してから再実行すると ${want} MiB になります）"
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
    echo "+ Docker Desktop のメモリ: ${want} MiB（次回の起動から反映されます）"
}

# Codex の設定のうち、すべてのマシンで統一する項目。config.toml は Codex 自身が書き換え、マシン固有のパスや
# 接続先も含まれるので、リンクせずに、不足している項目だけを追加する（手動で設定した値は変更しない）
# モデルと推論の強さは、マシンによって結果が変わらないように統一する（未設定だと、そのマシンの Codex の既定値になる）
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
    # 最初のテーブル（[...]）より前にある行だけが、トップレベルの設定になる
    if [ -f "$config" ] && sed '/^[[:space:]]*\[/,$d' "$config" | grep -q "^[[:space:]]*${key}[[:space:]]*="; then
        echo "✓ Codex の設定: $key"
        return 0
    fi
    if [ "$CHECK" -eq 1 ]; then
        fail "Codex の設定に項目がありません: ${key}（${config}）"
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
' "$config" "$line" || { fail "Codex の設定を書き込めませんでした: $config"; return 0; }
    echo "+ Codex の設定: $line"
}

echo ""
echo "=== パッケージ ==="
if [ "$RUN_BREW" -eq 1 ]; then
    ensure_brew
    # 再実行したときに、インストール済みのパッケージを意図せず更新しない
    export HOMEBREW_BUNDLE_NO_UPGRADE=1
    brewfiles=("$DOTPATH/Brewfile")
    [ "$HEADLESS" -eq 0 ] && brewfiles+=("$DOTPATH/Brewfile.desktop")
    for brewfile in "${brewfiles[@]}"; do
        if ! run "$BREW" bundle --file="$brewfile"; then
            fail "インストールできなかったパッケージがあります: ${brewfile}（brew bundle check --verbose --file=\"$brewfile\" で確認してください。手動でインストールしたアプリと重複する cask も含まれます）"
        fi
    done
elif [ "$CHECK" -eq 1 ]; then
    echo "パッケージは確認しません（--check）"
else
    echo "スキップしました（--no-brew）"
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
# 原本は agents/AGENTS.md の 1 つ。各エージェントが読み込む場所からリンクする
link "$DOTPATH/agents/AGENTS.md" "$HOME/.claude/CLAUDE.md"
link "$DOTPATH/agents/AGENTS.md" "$HOME/.codex/AGENTS.md"
link "$DOTPATH/agents/AGENTS.md" "$HOME/.gemini/GEMINI.md"

echo ""
echo "=== エージェントが使うコマンド ==="
# ファイルを本人の画面で開くコマンド。別のマシンで実行したときは、本人の手元の cmux に表示する
link "$DOTPATH/remote/show" "$HOME/.local/bin/show"
# 実行中のセッションを記録するコマンド。再起動のあとに復元するために使う（Claude Code のフックが呼び出す）
link "$DOTPATH/remote/agent-sessions" "$HOME/.local/bin/agent-sessions"
link "$DOTPATH/remote/tidy" "$HOME/.local/bin/remote-tidy"

echo "=== Claude Code の設定 ==="
link "$DOTPATH/claude/settings.json" "$HOME/.claude/settings.json"
link "$DOTPATH/claude/statusline.sh" "$HOME/.claude/statusline.sh"
link "$DOTPATH/claude/hooks/rm-rewrite.mjs" "$HOME/.claude/hooks/rm-rewrite.mjs"
link "$DOTPATH/claude/hooks/command-guard.mjs" "$HOME/.claude/hooks/command-guard.mjs"
link "$DOTPATH/claude/hooks/cmux-stop.mjs" "$HOME/.claude/hooks/cmux-stop.mjs"
link "$DOTPATH/claude/hooks/chrome-profile.mjs" "$HOME/.claude/hooks/chrome-profile.mjs"

echo ""
echo "=== Codex の設定 ==="
link "$DOTPATH/codex/hooks.json" "$HOME/.codex/hooks.json"
set_codex_config

install_cmux_hook

echo ""
echo "=== Antigravity の設定 ==="
set_antigravity_hooks

echo ""
echo "=== 自作のスキル ==="
# ほかの手段でインストールしたスキルと共存するので、ディレクトリごとにリンクする。~/.agents/skills は Codex が読み込む
for skill in "$DOTPATH"/agents/skills/*/; do
    [ -d "$skill" ] || continue
    link "${skill%/}" "$HOME/.claude/skills/$(basename "$skill")"
    link "${skill%/}" "$HOME/.agents/skills/$(basename "$skill")"
done

if [ "$HEADLESS" -eq 0 ]; then
    echo ""
    echo "=== 画面のあるマシン向け ==="
    link "$DOTPATH/ghostty" "$HOME/.config/ghostty"
    # cmux は端末の見た目とキーバインドを ghostty/config から読み込む。ここでリンクするのは cmux 固有の設定だけ
    link_cmux_config
    link "$DOTPATH/cmux/dock.json" "$HOME/.config/cmux/dock.json"
    # ドックの端末を開くスクリプト。dock.json が呼び出す
    link "$DOTPATH/cmux/dock-control" "$HOME/.config/cmux/dock-control"
    # 左のサイドバー。リンクを作成しただけでは切り替わらない。使うときは cmux sidebar select fleet を実行する
    link "$DOTPATH/cmux/sidebars/fleet.js" "$HOME/.config/cmux/sidebars/fleet.js"
    # サイドバーにマシンの状態を渡す常駐プロセス。cmux の中で開いたシェルがこのプロセスを起動する（.zshrc）
    link "$DOTPATH/cmux/sidebar-feed.py" "$HOME/.config/cmux/sidebar-feed.py"
    # スクリーンショットと Downloads を別のマシンへ同期し続ける常駐プロセス。端末のシェルがこのプロセスを起動する（.zshrc）
    link "$DOTPATH/remote/mirror.py" "$HOME/.config/remote/mirror.py"
    link "$DOTPATH/karabiner/karabiner.json" "$HOME/.config/karabiner/karabiner.json"

    VSCODE_USER_DIR="$HOME/Library/Application Support/Code/User"
    if [ -d "$VSCODE_USER_DIR" ]; then
        link "$DOTPATH/vscode/settings.json" "$VSCODE_USER_DIR/settings.json"
    else
        echo "VSCode の設定ディレクトリが無いため、設定のリンクをスキップしました（VSCode を一度起動してから再実行してください）"
    fi

    if [ "$CHECK" -eq 0 ] && command -v code >/dev/null 2>&1; then
        if [ "$DRY_RUN" -eq 1 ]; then
            # code コマンドは一覧を表示するだけでも設定ディレクトリを作成するので、呼び出さない
            echo "  (dry-run) vscode/extensions.txt のうち、未インストールの VSCode 拡張をインストール"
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
                    fail "VSCode 拡張をインストールできませんでした: $extension"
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
        echo "リポジトリと一致していない項目があります。" >&2
    else
        echo "セットアップは終了しましたが、失敗した処理があります。" >&2
    fi
    printf '%s' "$FAILURES" >&2
    exit 1
fi
if [ "$CHECK" -eq 1 ]; then
    echo "すべてリポジトリを指しています。"
    exit 0
fi
echo "セットアップが完了しました。シェルを開き直すか、exec \$SHELL -l を実行すると反映されます。"
