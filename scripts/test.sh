#!/bin/bash
# 手元の環境を変えずに dotfiles を検査する。一時ディレクトリを HOME にして install.sh を流す。
#   ./scripts/test.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 本物の brew、code、git を呼ばないよう、PATH を最小にする。必要な偽物は STUB に置く
SAFE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
STUB="$TMP/stub"
mkdir -p "$STUB"

die() { echo "FAIL: $*" >&2; exit 1; }

# macOS 標準の bash 3.2 で流す
install() { # HOME [引数...]
    local home="$1"; shift
    HOME="$home" PATH="$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew "$@" 2> "$TMP/stderr.log" || { cat "$TMP/stderr.log" >&2; return 1; }
    [ ! -s "$TMP/stderr.log" ] || { cat "$TMP/stderr.log" >&2; die "install.sh が標準エラーに出力した"; }
}

# HOME の中身（種類、リンク先、ファイルの中身）を 1 行ずつ書き出す。前後で比べるために使う
snapshot() {
    (cd "$1" && find . -print | LC_ALL=C sort | while IFS= read -r p; do
        if [ -L "$p" ]; then
            echo "L $p -> $(readlink "$p")"
        elif [ -d "$p" ]; then
            echo "D $p"
        else
            echo "F $p $(cksum < "$p")"
        fi
    done)
}

assert_link() { # リンク 期待するリンク先
    [ -L "$1" ] || die "リンクではない: $1"
    [ "$(readlink "$1")" = "$2" ] || die "リンク先が違う: $1 -> $(readlink "$1")（期待 $2）"
    [ -e "$1" ] || die "リンク先が存在しない: $1"
}

echo "== 構文 =="
/bin/bash -n install.sh
/bin/bash -n scripts/test.sh
for f in .zshrc zsh/*.zsh scripts/*.zsh; do
    zsh -n "$f"
done

echo "== 誤操作防止 =="
zsh -f scripts/test-guards.zsh .zshrc

echo "== 新しい HOME への導入 =="
for profile in macbook server; do
    home="$TMP/fresh-$profile"
    mkdir -p "$home/Library/Application Support/Code/User"
    echo "previous zshrc" > "$home/.zshrc"

    install "$home" --profile "$profile" > "$TMP/first.log"

    for f in .zshrc .zimrc .tachibanayu24.zsh-theme .gitconfig; do
        assert_link "$home/$f" "$ROOT/$f"
    done
    assert_link "$home/.config/nvim" "$ROOT/nvim"
    assert_link "$home/.config/dotfiles/profile.zsh" "$ROOT/zsh/$profile.zsh"
    grep -rqx "previous zshrc" "$home/.dotfiles-backup" || die "既存の .zshrc が退避されていない: $profile"

    if [ "$profile" = macbook ]; then
        assert_link "$home/.config/ghostty" "$ROOT/ghostty"
        assert_link "$home/.config/karabiner/karabiner.json" "$ROOT/karabiner/karabiner.json"
        # 空白を含むパス
        assert_link "$home/Library/Application Support/Code/User/settings.json" "$ROOT/vscode/settings.json"
    else
        [ ! -e "$home/.config/ghostty" ] || die "server に GUI の設定が入った"
        [ ! -e "$home/.config/karabiner" ] || die "server に GUI の設定が入った"
        [ ! -e "$home/Library/Application Support/Code/User/settings.json" ] || die "server に VSCode の設定が入った"
    fi

    # 2 回目は、プロファイルを指定しなくても同じものが選ばれ、HOME の中身が 1 つも変わらない
    snapshot "$home" > "$TMP/before.txt"
    install "$home" > "$TMP/second.log"
    snapshot "$home" > "$TMP/after.txt"
    diff "$TMP/before.txt" "$TMP/after.txt" > /dev/null || { diff "$TMP/before.txt" "$TMP/after.txt" || true; die "2 回目の実行で HOME が変わった: $profile"; }
    grep -q "profile:  $profile" "$TMP/second.log" || die "前回のプロファイルが引き継がれていない: $profile"
    echo "ok: $profile"
done

echo "== プロファイルの切り替え =="
home="$TMP/fresh-macbook"
install "$home" --profile server > /dev/null
assert_link "$home/.config/dotfiles/profile.zsh" "$ROOT/zsh/server.zsh"
install "$home" > "$TMP/switch.log"
grep -q "profile:  server" "$TMP/switch.log" || die "切り替えたプロファイルが引き継がれていない"
# server のシェルには、権限確認を飛ばすエイリアスが無い
if HOME="$home" zsh -f -c 'source "$HOME/.config/dotfiles/profile.zsh"; alias claude-yolo' > /dev/null 2>&1; then
    die "server に切り替えた後も claude-yolo が定義されている"
fi
if grep -q "dangerously-skip-permissions" zsh/server.zsh; then
    die "server プロファイルに権限確認を飛ばす設定がある"
fi
echo "ok"

echo "== 既にあるリンクの保全 =="
home="$TMP/links"
mkdir -p "$home/elsewhere"
echo "other zshrc" > "$home/elsewhere/zshrc"
ln -s "elsewhere/zshrc" "$home/.zshrc"          # 別の場所を指す相対リンク
ln -s "/nonexistent/gitconfig" "$home/.gitconfig"  # 切れたリンク
install "$home" --profile server > /dev/null
assert_link "$home/.zshrc" "$ROOT/.zshrc"
assert_link "$home/.gitconfig" "$ROOT/.gitconfig"
bak="$(echo "$home"/.dotfiles-backup/*)"
[ "$(readlink "$bak/.zshrc")" = "elsewhere/zshrc" ] || die "元のリンクが、指す先ごと退避されていない"
[ "$(readlink "$bak/.gitconfig")" = "/nonexistent/gitconfig" ] || die "切れたリンクが退避されていない"
[ "$(cat "$home/elsewhere/zshrc")" = "other zshrc" ] || die "リンクが指していたファイルが変わった"
echo "ok"

echo "== 続けて流しても退避が上書きされない =="
home="$TMP/collision"
mkdir -p "$home"
echo "first" > "$home/.zshrc"
install "$home" --profile server > /dev/null
rm "$home/.zshrc"
echo "second" > "$home/.zshrc"                   # アプリがリンクを実ファイルに置き換えた状況
install "$home" > /dev/null
[ "$(ls "$home/.dotfiles-backup" | wc -l | tr -d ' ')" = 2 ] || die "退避先が実行ごとに分かれていない"
grep -rqx "first" "$home/.dotfiles-backup" || die "1 回目の退避が失われた"
grep -rqx "second" "$home/.dotfiles-backup" || die "2 回目の退避が無い"
echo "ok"

echo "== リンクを張れなかったら元に戻す =="
home="$TMP/lnfail"
mkdir -p "$home"
echo "keep me" > "$home/.zshrc"
printf '#!/bin/sh\nexit 1\n' > "$STUB/ln"; chmod +x "$STUB/ln"
if HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew --profile server > "$TMP/lnfail.log" 2>&1; then
    die "リンクに失敗したのに終了コードが 0"
fi
rm "$STUB/ln"
[ ! -L "$home/.zshrc" ] && [ "$(cat "$home/.zshrc")" = "keep me" ] || die "失敗した後、元のファイルが戻っていない"
echo "ok"

echo "== リポジトリがホームにある場合 =="
home="$TMP/homerepo"
mkdir -p "$home"
tar cf - --exclude .git . | (cd "$home" && tar xf -)
HOME="$home" PATH="$SAFE_PATH" /bin/bash "$home/install.sh" --no-brew --profile server > /dev/null 2> "$TMP/homerepo.err"
[ ! -s "$TMP/homerepo.err" ] || { cat "$TMP/homerepo.err"; die "エラーが出た"; }
[ -f "$home/.zshrc" ] && [ ! -L "$home/.zshrc" ] || die ".zshrc が自分自身へのリンクに置き換わった"
cmp -s "$home/.zshrc" "$ROOT/.zshrc" || die ".zshrc の中身が変わった"
echo "ok"

echo "== dry-run は何も作らず、code も呼ばない =="
home="$TMP/dry"
mkdir -p "$home"
printf '#!/bin/sh\necho called >> "%s/code-called"\n' "$TMP" > "$STUB/code"; chmod +x "$STUB/code"
HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew --profile macbook --dry-run > /dev/null
[ -z "$(ls -A "$home")" ] || die "dry-run がファイルを作った"
[ ! -e "$TMP/code-called" ] || die "dry-run が code コマンドを呼んだ"
echo "ok"

echo "== VSCode 拡張の失敗は終了コードに出る =="
home="$TMP/ext"
mkdir -p "$home"
cat > "$STUB/code" <<'CODE'
#!/bin/sh
[ "$1" = "--list-extensions" ] && exit 0
[ "$2" = "esbenp.prettier-vscode" ] && exit 1
exit 0
CODE
if HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash "$ROOT/install.sh" --no-brew --profile macbook > "$TMP/ext.log" 2>&1; then
    die "拡張の導入に失敗したのに終了コードが 0"
fi
grep -q "esbenp.prettier-vscode" "$TMP/ext.log" || die "失敗した拡張の名前が出ていない"
if grep -q "✓ VSCode 拡張" "$TMP/ext.log"; then die "失敗したのに成功の表示が出た"; fi
assert_link "$home/.zshrc" "$ROOT/.zshrc"       # 失敗があってもリンクは張り終えている
rm "$STUB/code"
echo "ok"

echo "== 標準入力から流す（curl | bash と同じ形） =="
# 偽の git: clone されたら、このリポジトリの中身を置く
cat > "$STUB/git" <<GIT
#!/bin/sh
case "\$1" in
    --version) echo "git version stub" ;;
    clone) mkdir -p "\$3" && (cd "$ROOT" && tar cf - --exclude .git .) | (cd "\$3" && tar xf -) ;;
    *) exit 1 ;;
esac
GIT
chmod +x "$STUB/git"
home="$TMP/pipe"
mkdir -p "$home"
HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash -s -- --profile server --no-brew < install.sh > "$TMP/pipe.log" 2>&1 || { cat "$TMP/pipe.log"; die "標準入力からの実行が失敗した"; }
checkout="$home/Workspace/tachibanayu24/.dotfiles"
assert_link "$home/.zshrc" "$checkout/.zshrc"
assert_link "$home/.config/dotfiles/profile.zsh" "$checkout/zsh/server.zsh"

# 既に古い版が置かれていたら、それを実行せずに止まる
home="$TMP/pipe-old"
old="$home/Workspace/tachibanayu24/.dotfiles"
mkdir -p "$old"
printf '#!/bin/sh\necho ran >> "%s/old-ran"\n' "$TMP" > "$old/install.sh"; chmod +x "$old/install.sh"
touch "$old/Brewfile"
if HOME="$home" PATH="$STUB:$SAFE_PATH" /bin/bash -s -- --profile server --no-brew < install.sh > "$TMP/pipe-old.log" 2>&1; then
    die "古い版があるのに終了コードが 0"
fi
[ ! -e "$TMP/old-ran" ] || die "古い版の install.sh を実行した"

# 標準入力からでも --help が出る
HOME="$TMP/pipe" PATH="$SAFE_PATH" /bin/bash -s -- --help < install.sh | grep -q -- "--profile server" || die "標準入力からの --help が壊れている"
echo "ok"

echo "すべて通った"
