#!/bin/zsh
# .zshrc の誤操作防止が、ブロックすべきコマンドだけをブロックするかをテストする。
# 使い方: zsh -f scripts/test-guards.zsh .zshrc
#
# 前半は判定の関数を直接呼び出す。後半は擬似端末で対話シェルを起動し、
# preexec フックとして実際にブロックされるか（エイリアスの展開を含む）を確認する。

src=${1:A}
guards=$(awk '/^# >>> guards/,/^# <<< guards/' $src)
[[ -n $guards ]] || { print "guards の範囲が見つからない: $src"; exit 1 }
eval "$guards"

fail=0
t() { # 期待(block|allow) コマンド [カレントディレクトリ]
  local expect=$1 cmd=$2 r
  local PWD=${3:-/tmp/work}
  if _is_dangerous_command "$cmd"; then r=block; else r=allow; fi
  [[ $r == $expect ]] || { print "FAIL: expected $expect got $r: $cmd (PWD=$PWD)"; fail=1 }
}

# git
t block 'git push origin main'
t block 'git push origin HEAD'
t block 'true && git push origin main'
t block 'git add . ; git push origin master'
t block 'sudo git push origin main'
t block 'git push origin main --force'
t block 'git push -f origin main'
t block 'git push -u origin main'
t block 'git push -o ci.skip origin main'
t block 'git push --force-with-lease origin main'
t block 'git push origin feature/x main'
t block 'git push origin HEAD:main'
t block 'git push origin +main'
t block 'git push origin feature/x:refs/heads/main'
t block 'git push origin "main"'
t block 'git push origin :main'
t block 'git push origin --delete main'
t block 'git -C x push origin main'
t block 'git -c a.b=c --no-pager push origin main'
t block '/usr/bin/git push origin main'
t allow 'git push origin feature/x'
t allow 'git push -u origin feature/x'
t allow 'git push -f origin feature/main'
t allow 'git push origin HEAD:feature/x'
t allow 'git push origin main:feature/x'
t allow 'git push -o main origin feature/x'
t allow 'git -C push log origin main'
t allow 'git log origin main'
t allow '\/usr/bin/git push origin main'
t allow 'git push'
t allow '\git push origin main'
t allow 'echo git push origin main'

# rm: ルートとホーム
t block 'rm -rf /'
t block 'rm -fr /*'
t block 'rm -r -f ~'
t block 'rm -rf ~/'
t block 'rm -Rf ~/*'
t block 'rm -rf $HOME'
t block 'rm -rf "$HOME"'
t block 'rm -rf "${HOME}"'
t block 'rm -rf ${HOME}/'
t block 'rm -rf "$HOME"/*'
t block "rm -rf $HOME"
t block "rm -rf '$HOME'"
t block 'rm --recursive --force /'
t block 'rm -rf -- /'
t block 'sudo rm -rf "$HOME"'
t block 'sudo -u root rm -rf /'
t block 'FOO=1 rm -rf ~'
t block 'command rm -rf ~'
t block 'ls && rm -rf ~'
t block 'ls | xargs echo; rm -rf /'
t block '(rm -rf ~)'
t block '( cd x && rm -rf ~ ) & ls'
t block '{ rm -rf ~; }'
t block 'if true; then rm -rf ~; fi'
t block 'if rm -rf ~; then ls; fi'
t block 'if true; then ls; else rm -rf ~; fi'
t block 'while true; do rm -rf ~; done'
t block 'case x in a) rm -rf ~;; esac'
t block '! rm -rf ~'
t block 'env -i rm -rf ~'
t block 'env -u FOO BAR=1 rm -rf ~'
t block 'exec -a name rm -rf ~'
t block 'command -p rm -rf ~'
t block '/bin/rm -rf ~'
t block 'sudo /bin/rm -rf /'
t block 'rm -rf //'
t block 'rm -rf //*'
t block 'rm -rf ~//'
t block 'rm -rf "$HOME"//*'

# rm: ブロックしないもの
t allow 'rm -rf /tmp/foo'
t allow 'rm -rf ~/Downloads/foo'
t allow 'rm -rf ./build'
t allow 'rm -rf node_modules'
t allow 'rm /'
t allow 'rm -f ~/a.txt'
t allow 'rm -rf "~"'
t allow "rm -rf '\$HOME'"
t allow "rm -rf '~'"
t allow 'rm -rf build && ls /'
t allow 'rm -rf build; cd ~'
t allow 'rm -rf .'
t allow 'rm -rf *'
t allow '\rm -rf /'
t allow '\/bin/rm -rf /'
t allow 'env -i rm -rf ./build'
t allow '(rm -rf ./build)'
t allow 'if true; then rm -rf ./build; fi'
t allow 'echo then rm -rf /'
t allow 'rm -rf /tmp//foo'
t allow 'echo rm -rf /'

# rm: カレントディレクトリの全体
t block 'rm -rf .' /
t block 'rm -rf *' /
t block 'rm -rf *' $HOME
t block 'rm -rf ./*' $HOME

# code
t block 'code /'
t block 'code ,.'
t allow 'code .'

# そのほか
t allow 'ls'
t allow ''
t allow 'echo "a ; b"'

(( fail )) && exit 1
print "guard: 判定 ok"

# ---- 擬似端末で、フックとしてブロックされるかを確認する ----
zmodload zsh/zpty || { print "zpty が使えないため、フックのテストをスキップしました"; exit 0 }

tmp=$(mktemp -d)
log=$tmp/reached.log
: > $log

cat > $tmp/.zshrc <<RC
$guards
autoload -Uz add-zsh-hook
add-zsh-hook preexec _block_dangerous_command
alias g='git'
# 本物のコマンドを実行せず、ブロックされずに到達したことだけを記録する
git() { print "git \$*" >> $log }
rm() { print "rm \$*" >> $log }
PS1='> '
RC

zpty hook env ZDOTDIR=$tmp LOGF=$log TERM=dumb zsh -i
# 後始末の trap は、擬似端末を作成したあとに設定する。先に設定すると、擬似端末の側のプロセスにも引き継がれ、
# 擬似端末の中のシェルが終了しきる前に zpty -d で停止されたとき、そのシェルが $tmp を削除してしまう（結果を読む前に消える）
trap 'rm -rf $tmp' EXIT

# 端末の出力を読み捨てる（溜まったままにすると、擬似端末の中のシェルが停止する）
drain() { local chunk; while zpty -r -t hook chunk 2>/dev/null; do :; done }

# コマンドを 1 つ送り、擬似端末の中のシェルが次のコマンドを受け付けるまで待つ
n=0
send() {
  local i
  (( n++ ))
  zpty -w hook "$1"
  sleep 0.3; drain
  zpty -w hook "print SYNC$n >> \$LOGF"
  for i in {1..50}; do
    drain
    grep -qx "SYNC$n" $log && return 0
    sleep 0.1
  done
  print "FAIL: 擬似端末の中のシェルが応答しない: $1"
  exit 1
}

sleep 0.5; drain
send 'git push origin main'          # ブロックされる
send 'g push origin main'            # エイリアス経由でもブロックされる
send 'true && g push origin main'    # && に続くコマンドでもブロックされる
send 'rm -rf ~'                      # ブロックされる
send '(rm -rf ~)'                    # サブシェルの中でもブロックされる
send 'git push -f origin HEAD:main'  # オプションと refspec の書き方によらずブロックされる
send 'git push origin feature/x'     # 実行される
send 'g status'                      # 実行される
send '\git push origin main'         # \ を付ければ実行される
send 'rm -rf ./build'                # 実行される
zpty -w hook 'exit'
sleep 0.3
zpty -d hook 2>/dev/null

expected=$'git push origin feature/x\ngit status\ngit push origin main\nrm -rf ./build'
actual=$(grep -v '^SYNC' $log)
if [[ $actual != $expected ]]; then
  print "FAIL: ブロックされずに実行されたコマンドが期待と異なる"
  print -r -- "[期待]"; print -r -- $expected
  print -r -- "[実際]"; print -r -- $actual
  exit 1
fi
print "guard: フック ok"
