#!/bin/zsh
# .zshrc の、別のマシンで開発するためのコマンド（rshell、rscreen など）をテストする。本物の cmux、ssh、open は呼び出さない。
# 使い方: zsh -f scripts/test-remote.zsh .zshrc

src=${1:A}
block=$(awk '/^# >>> remote/,/^# <<< remote/' $src)
[[ -n $block ]] || { print "remote の範囲が見つからない: $src"; exit 1 }

tmp=$(mktemp -d) || exit 1; trap 'rm -rf $tmp' EXIT
mkdir -p $tmp/bin $tmp/home/Workspace/me/my\ app
for c in cmux open; do
  print -r -- '#!/bin/sh
printf "%s\n" "$@" > "'$tmp'/'$c'.args"
printf "%s\n" "$@" >> "'$tmp'/'$c'.all"
cat > /dev/null  # 本物が標準入力を読んでも、rrestore の一覧が読み取られないことを確認する
[ "$1" = ssh ] && echo "OK workspace:7 surface:8"
[ "$1" = read-screen ] && [ ! -f "'$tmp'/blank" ] && echo " % "
exit 0' > $tmp/bin/$c
done
print -r -- '#!/bin/sh
# rrestore が、接続先の記録を読む
if [ "$1" != -G ]; then
  printf "%s\n" "$*" >> "'$tmp'/ssh.all"
  case "$*" in *remote-tidy*) exit 0 ;; esac
  [ -f "'$tmp'/lost" ] || exit 255
  cat "'$tmp'/lost"; exit 0
fi
printf "user %s\nhostname %s.example\nport 22\n" "u-$2" "$2"' > $tmp/bin/ssh
chmod +x $tmp/bin/*
PATH=$tmp/bin:/usr/bin:/bin
HOME=$tmp/home
eval "$block"

fail=0
check() { [[ "$2" == "$3" ]] || { print "FAIL: $1\n  期待: $3\n  実際: $2"; fail=1 } }
args() { [[ -f $tmp/$1.args ]] && cat $tmp/$1.args; rm -f $tmp/$1.args }

# 接続先を設定していないマシンでは、何も開かない
unset REMOTE_DEV_HOST
rshell $HOME/Workspace/me 2> /dev/null && { print "FAIL: 接続先が無いのに rshell が成功した"; fail=1 }
check "接続先が無ければ cmux を呼び出さない" "$(args cmux)" ""

REMOTE_DEV_HOST=box
cd $HOME/Workspace/me
rshell
check "カレントディレクトリと同じ場所を、接続先で開く" "$(args cmux)" "ssh
box
--name
me
--command
cd ~/Workspace/me && exec zsh -li"

rshell "$HOME/Workspace/me/my app"
check "空白を含むパス" "$(args cmux | tail -1)" 'cd ~/Workspace/me/my\ app && exec zsh -li'

rshell /usr/bin 2> /dev/null && { print "FAIL: ホームディレクトリの外で rshell が成功した"; fail=1 }
check "ホームディレクトリの外では cmux を呼び出さない" "$(args cmux)" ""

# rclaude は、同じ場所を開いて、シェルから Claude Code を起動する
rm -f $tmp/cmux.all
cd "$HOME/Workspace/me/my app"
rclaude --resume
check "rclaude --resume" "$(cat $tmp/cmux.all)" "ssh
box
--name
my app
--command
cd ~/Workspace/me/my\ app && exec zsh -li
read-screen
--workspace
workspace:7
send
--workspace
workspace:7
--paste
claude --resume
send-key
--workspace
workspace:7
enter"
rm -f $tmp/cmux.all; rclaude --continue; check "rclaude --continue" "$(grep -x 'claude.*' $tmp/cmux.all)" "claude --continue"
rm -f $tmp/cmux.all; rclaude; check "rclaude だけなら新しいセッション" "$(grep -x 'claude.*' $tmp/cmux.all)" "claude"
rm -f $tmp/cmux.all; rclaude --resume "a b; rm x"; check "引数は 1 つずつクォートして渡される" "$(grep -x 'claude.*' $tmp/cmux.all)" "claude --resume a\ b\;\ rm\ x"
rm -f $tmp/cmux.all; rclaude $'a\nb'; check "改行を含む引数は、途中で送信されないよう 1 行のまま貼り付ける" "$(grep -x -A1 -e --paste $tmp/cmux.all)" "--paste
claude a\$'\\n'b"
rm -f $tmp/cmux.all; rclaude-yolo --continue; check "rclaude-yolo は権限確認をスキップして起動する" "$(grep -x 'claude.*' $tmp/cmux.all)" "claude --dangerously-skip-permissions --continue"
rm -f $tmp/cmux.all; touch $tmp/blank
REMOTE_READY_SECONDS=1 rclaude 2> /dev/null && { print "FAIL: シェルが起動しないのに rclaude が成功した"; fail=1 }
grep -qx send $tmp/cmux.all && { print "FAIL: プロンプトが表示されていないのにコマンドを入力した"; fail=1 }
rm -f $tmp/blank $tmp/cmux.all $tmp/cmux.args
cd /usr/bin; rclaude 2> /dev/null && { print "FAIL: ホームディレクトリの外で rclaude が成功した"; fail=1 }
check "ホームディレクトリの外では cmux を呼び出さない" "$(args cmux)" ""
cd $HOME/Workspace/me

rscreen
check "画面共有は、SSH の設定からユーザーとホストを取得する" "$(args open)" "vnc://u-box@box.example"
REMOTE_SCREEN_HOST=box-admin
rscreen
check "画面共有の接続先を別に設定できる" "$(args open)" "vnc://u-box-admin@box-admin.example"
rscreen other
check "画面共有の接続先を引数で渡せる" "$(args open)" "vnc://u-other@other.example"

# ワークスペースを開く前に、接続先に残った端末を掃除する。-n では掃除もしない
tidied() { grep -c "remote-tidy" $tmp/ssh.all 2> /dev/null; rm -f $tmp/ssh.all }
rm -f $tmp/ssh.all; rshell > /dev/null; check "rshell は開く前に掃除する" "$(tidied)" 1
rm -f $tmp/cmux.args
rclaude > /dev/null; check "rclaude は開く前に掃除する" "$(tidied)" 1
rtidy -n; check "rtidy -n は一覧表示だけ" "$(grep -o "remote-tidy.*" $tmp/ssh.all)" "remote-tidy -n"
rm -f $tmp/ssh.all $tmp/cmux.all $tmp/cmux.args

# 接続先が再起動したあとに、実行中だったセッションを復元する
unset REMOTE_SCREEN_HOST
rm -f $tmp/cmux.all
rrestore > /dev/null 2>&1 && { print "FAIL: 接続先から一覧を取得できないのに rrestore が成功した"; fail=1 }
printf '%s\t%s\t%s\n' "/far/Work/my app" "11111111-aaaa-4bbb-8ccc-222222222222" "直す件" "/far/Work/lib" "33333333-aaaa-4bbb-8ccc-444444444444" "" "/far/evil" 'x; rm -rf /' "bad" > $tmp/lost
check "-n は一覧だけを表示する" "$(rrestore -n)" "my app  直す件
lib  33333333-aaaa-4bbb-8ccc-444444444444"
check "-n は cmux を呼び出さない" "$(cat $tmp/cmux.all 2> /dev/null)" ""
check "-n は掃除もしない" "$(grep -c remote-tidy $tmp/ssh.all)" 0
rrestore > /dev/null || { print "FAIL: すべて復元できたのに rrestore が失敗した"; fail=1 }
# シェルを開いてからコマンドを入力する（初期コマンドとして起動すると、claude を終了したときにワークスペースごと閉じる）
check "セッションごとに、その場所のワークスペースを開いて、シェルから再開する" "$(cat $tmp/cmux.all)" "ssh
box
--name
my app
--no-focus
--command
cd /far/Work/my\ app && exec zsh -li
read-screen
--workspace
workspace:7
send
--workspace
workspace:7
--paste
claude --resume 11111111-aaaa-4bbb-8ccc-222222222222
send-key
--workspace
workspace:7
enter
rename-workspace
--workspace
workspace:7
my app
ssh
box
--name
lib
--no-focus
--command
cd /far/Work/lib && exec zsh -li
read-screen
--workspace
workspace:7
send
--workspace
workspace:7
--paste
claude --resume 33333333-aaaa-4bbb-8ccc-444444444444
send-key
--workspace
workspace:7
enter
rename-workspace
--workspace
workspace:7
lib"
# プロンプトが表示されるまで入力しない
rm -f $tmp/cmux.all; touch $tmp/blank
printf '%s\t%s\t%s\n' "/far/Work/lib" "33333333-aaaa-4bbb-8ccc-444444444444" "" > $tmp/lost
check "シェルが起動しなければ、復元できなかったことを表示する" "$(REMOTE_READY_SECONDS=1 rrestore 2>&1)" "lib  33333333-aaaa-4bbb-8ccc-444444444444
  セッションを復元できませんでした: lib"
check "復元できなかったワークスペースは閉じてから、1 回だけ再試行する" "$(grep -xE 'ssh|close-workspace|workspace:7' $tmp/cmux.all | uniq)" "ssh
workspace:7
close-workspace
workspace:7
ssh
workspace:7
close-workspace
workspace:7"
REMOTE_READY_SECONDS=1 rrestore > /dev/null 2>&1 && { print "FAIL: 復元できなかったセッションがあるのに rrestore が成功した"; fail=1 }
grep -qx send $tmp/cmux.all && { print "FAIL: プロンプトが表示されていないのにコマンドを入力した"; fail=1 }
rm -f $tmp/blank
: > $tmp/lost
check "復元するセッションが無いとき" "$(rrestore)" "復元するセッションはありません"
rm -f $tmp/cmux.args

# cmux ssh の接続先では、cmux の shim を PATH の先頭に戻す
shims=$(awk '/^# >>> cmux-shims/,/^# <<< cmux-shims/' $src)
[[ -n $shims ]] || { print "FAIL: cmux-shims の範囲が見つからない"; fail=1 }
mkdir -p $tmp/data/cmux-tui/shims
shim_path() { (path=(/a $tmp/data/cmux-tui/shims /b); XDG_DATA_HOME=$1; CMUX_TUI_SOCKET=$2; eval "$shims"; print -r -- $PATH) }
check "cmux の端末では、shim を先頭に戻す" "$(shim_path $tmp/data sock)" "$tmp/data/cmux-tui/shims:/a:/b"
check "cmux の端末の外では、PATH を変えない" "$(shim_path $tmp/data '')" "/a:$tmp/data/cmux-tui/shims:/b"
check "shim が無ければ、PATH を変えない" "$(shim_path $tmp/none sock)" "/a:$tmp/data/cmux-tui/shims:/b"

# cmux ssh の接続先では、Claude Code に画像を端末へ表示させる
images=$(awk '/^# >>> cmux-images/,/^# <<< cmux-images/' $src)
[[ -n $images ]] || { print "FAIL: cmux-images の範囲が見つからない"; fail=1 }
force_images() { (unset CLAUDE_CODE_FORCE_TERMINAL_IMAGES; CMUX_TUI_SOCKET=$1; eval "$images"; print -r -- "${CLAUDE_CODE_FORCE_TERMINAL_IMAGES-unset}") }
check "cmux の端末では、画像の表示を強制する" "$(force_images sock)" "1"
check "cmux の端末の外では、画像の表示を強制しない" "$(force_images '')" "unset"
exported() { (unset CLAUDE_CODE_FORCE_TERMINAL_IMAGES; CMUX_TUI_SOCKET=sock; eval "$images"; /usr/bin/env | grep -c '^CLAUDE_CODE_FORCE_TERMINAL_IMAGES=1$') }
check "画像の表示の強制を、子プロセスへ渡す" "$(exported)" "1"

(( fail )) && exit 1
print "ok"
