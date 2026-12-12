#!/bin/bash
# 落ち着いた配色のステータスライン
input=$(cat)
cwd=$(echo "$input" | jq -r '.workspace.current_dir // .cwd')
model=$(echo "$input" | jq -r '.model.display_name // "Claude"')
dir=$(basename "$cwd")
branch=$(git -C "$cwd" branch --show-current 2>/dev/null)

sep="\033[38;5;240m · \033[0m"
printf "\033[38;5;180m%s\033[0m" "$model"
printf "%b\033[38;5;109m %s\033[0m" "$sep" "$dir"
[ -n "$branch" ] && printf "%b\033[38;5;108m %s\033[0m" "$sep" "$branch"
