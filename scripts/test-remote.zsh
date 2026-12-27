#!/bin/zsh
# .zshrc の、別のマシンで開発するための入口（rdev、rscreen）を確かめる。本物の cmux、ssh、open は呼ばない。
# 使い方: zsh -f scripts/test-remote.zsh .zshrc

src=${1:A}
block=$(awk '/^# >>> remote/,/^# <<< remote/' $src)
[[ -n $block ]] || { print "remote の範囲が見つからない: $src"; exit 1 }

tmp=$(mktemp -d); trap 'rm -rf $tmp' EXIT
mkdir -p $tmp/bin $tmp/home/Workspace/me/my\ app
for c in cmux open; do
  print -r -- '#!/bin/sh
printf "%s\n" "$@" > "'$tmp'/'$c'.args"' > $tmp/bin/$c
done
print -r -- '#!/bin/sh
[ "$1" = -G ] || exit 2
printf "user %s\nhostname %s.example\nport 22\n" "u-$2" "$2"' > $tmp/bin/ssh
chmod +x $tmp/bin/*
PATH=$tmp/bin:/usr/bin:/bin
HOME=$tmp/home
eval "$block"

fail=0
check() { [[ "$2" == "$3" ]] || { print "FAIL: $1\n  期待: $3\n  実際: $2"; fail=1 } }
args() { [[ -f $tmp/$1.args ]] && cat $tmp/$1.args; rm -f $tmp/$1.args }

# 接続先を決めていないマシンでは、何も開かない
unset REMOTE_DEV_HOST
rdev $HOME/Workspace/me 2> /dev/null && { print "FAIL: 接続先が無いのに rdev が成功した"; fail=1 }
check "接続先が無ければ cmux を呼ばない" "$(args cmux)" ""

REMOTE_DEV_HOST=box
cd $HOME/Workspace/me
rdev
check "今いる場所を、接続先の同じ場所で開く" "$(args cmux)" "ssh
box
--name
me @box
--command
cd ~/Workspace/me && exec zsh -li"

rdev "$HOME/Workspace/me/my app"
check "空白のある場所" "$(args cmux | tail -1)" 'cd ~/Workspace/me/my\ app && exec zsh -li'

rdev /usr/bin 2> /dev/null && { print "FAIL: ホームの外で rdev が成功した"; fail=1 }
check "ホームの外では cmux を呼ばない" "$(args cmux)" ""

rscreen
check "画面共有は、SSH の設定からユーザーとホストを引く" "$(args open)" "vnc://u-box@box.example"
REMOTE_SCREEN_HOST=box-admin
rscreen
check "画面共有の接続先を分けられる" "$(args open)" "vnc://u-box-admin@box-admin.example"
rscreen other
check "画面共有の接続先を引数で渡せる" "$(args open)" "vnc://u-other@other.example"

(( fail )) && exit 1
print "ok"
