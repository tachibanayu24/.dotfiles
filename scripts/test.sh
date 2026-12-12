#!/bin/bash
# 手元の環境を変えずに dotfiles を検査する。一時ディレクトリを HOME にして install.sh を流す。
#   ./scripts/test.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "== 構文 =="
bash -n install.sh
bash -n scripts/test.sh
for f in .zshrc zsh/*.zsh scripts/*.zsh; do
    zsh -n "$f"
done

echo "== 誤操作防止 =="
zsh -f scripts/test-guards.zsh .zshrc

echo "== install.sh =="
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# VSCode の拡張を実際に入れないよう、code コマンドを PATH から外す
SAFE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"

for profile in macbook server; do
    home="$TMP/$profile"
    mkdir -p "$home"
    echo "previous" > "$home/.zshrc"

    HOME="$home" PATH="$SAFE_PATH" ./install.sh --profile "$profile" --no-brew > "$TMP/first.log"

    # 既にあったファイルは退避されている
    grep -rq "previous" "$home/.dotfiles-backup" || { echo "退避されていない: $profile"; exit 1; }
    # リンクが張られている
    for f in .zshrc .zimrc .gitconfig .config/nvim .config/dotfiles/profile.zsh; do
        [ -L "$home/$f" ] || { echo "リンクが無い: $profile $f"; exit 1; }
    done
    [ "$(readlink "$home/.config/dotfiles/profile.zsh")" = "$ROOT/zsh/$profile.zsh" ] || { echo "プロファイルが違う: $profile"; exit 1; }

    # 2 回目は何も変えない（プロファイルは前回の記録から決まる）
    HOME="$home" PATH="$SAFE_PATH" ./install.sh --no-brew > "$TMP/second.log"
    if grep -qE '^(\+|→)' "$TMP/second.log"; then
        echo "2 回目の実行で変更があった: $profile"
        cat "$TMP/second.log"
        exit 1
    fi
    echo "ok: $profile"
done

# 画面のない機械には、権限確認を飛ばすエイリアスと GUI の設定を入れない
if grep -q "dangerously-skip-permissions" zsh/server.zsh; then
    echo "server プロファイルに権限確認を飛ばす設定がある"; exit 1
fi
[ ! -e "$TMP/server/.config/ghostty" ] || { echo "server に GUI の設定が入った"; exit 1; }

# dry-run は何も作らない
home="$TMP/dry"
mkdir -p "$home"
HOME="$home" PATH="$SAFE_PATH" ./install.sh --profile macbook --no-brew --dry-run > /dev/null
[ -z "$(ls -A "$home")" ] || { echo "dry-run がファイルを作った"; exit 1; }

echo "すべて通った"
