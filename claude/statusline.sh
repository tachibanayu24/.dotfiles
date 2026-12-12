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

# cmux の中で動いているときは、コンテキストの使用率をサイドバーの進捗バーにも出す。
# どのワークスペースのセッションが上限に近いかを、開かずに見分けるため
if [ -n "$CMUX_WORKSPACE_ID" ] && command -v cmux >/dev/null 2>&1; then
    used=$(echo "$input" | jq -r '.context_window.used_percentage // empty' 2>/dev/null)
    used=${used%.*}
    # ステータスラインは頻繁に描き直される。値が変わったときだけ cmux を呼ぶ
    memo="${TMPDIR:-/tmp}/claude-statusline-context-$CMUX_WORKSPACE_ID"
    if [ -n "$used" ] && [ "$used" != "$(cat "$memo" 2>/dev/null)" ]; then
        echo "$used" > "$memo"
        fraction=$(awk -v p="$used" 'BEGIN { if (p > 100) p = 100; if (p < 0) p = 0; printf "%.2f", p / 100 }')
        # 表示を待たせないよう裏で送る
        cmux set-progress "$fraction" --label "context ${used}%" >/dev/null 2>&1 &
    fi
fi
