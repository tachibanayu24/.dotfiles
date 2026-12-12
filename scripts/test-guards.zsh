#!/bin/zsh
# .zshrc の誤操作防止（_is_dangerous_command）が、止めるべきものだけを止めるかを確かめる。
# 使い方: zsh -f scripts/test-guards.zsh .zshrc
src=$1
# 関数定義だけを取り出して読み込む
eval "$(awk '/^_is_dangerous_command\(\) \{/,/^}/' $src)"
fail=0
t() { # expect cmd [pwd]
  local expect=$1 cmd=$2; local PWD=${3:-/tmp/work}
  if _is_dangerous_command "$cmd"; then r=block; else r=allow; fi
  [[ $r == $expect ]] || { print "FAIL: expected $expect got $r: $cmd (PWD=$PWD)"; fail=1 }
}
t block 'git push origin main'
t block 'git push origin HEAD'
t allow 'git push origin feature/x'
t allow 'git push'
t allow '\git push origin main'
t block 'rm -rf /'
t block 'rm -fr /*'
t block 'rm -r -f ~'
t block 'rm -rf ~/'
t block 'rm -rf $HOME'
t block 'rm -rf "$HOME"'
t block "rm -rf $HOME"
t block 'rm --recursive --force /'
t block 'rm -Rf ~/*'
t allow 'rm -rf /tmp/foo'
t allow 'rm -rf ~/Downloads/foo'
t allow 'rm -rf ./build'
t allow 'rm -rf node_modules'
t allow 'rm /'
t allow 'rm -f ~/a.txt'
t allow 'rm -rf .'
t block 'rm -rf .' /
t block 'rm -rf *' /
t block 'rm -rf *' $HOME
t allow 'rm -rf *'
t allow '\rm -rf /'
t block 'code /'
t block 'code ,.'
t allow 'code .'
t allow 'ls'
t allow ''
(( fail )) && exit 1; print "guard tests ok"
