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

# 利用枠（5 時間や 7 日で使った割合と、戻る時刻）が分かるときは、置き場のファイルに書く。
# 利用枠を出す画面がこれを読んで、どのアカウントがあるかを知り、問い合わせられないときの数字にも使う。
# 1 契約 1 ファイルで、設定の置き場所を分けて複数のアカウントを使うときは、その置き場所の名前で区別する
limits=$(echo "$input" | jq -c '
    [(.rate_limits // {}) | to_entries[]
     | select((.value | type) == "object" and .value.used_percentage != null)
     | {label: ({five_hour: "5h", seven_day: "7d"}[.key] // .key),
        used: (.value.used_percentage | floor), resetsAt: (.value.resets_at // 0)}]
    | sort_by(.resetsAt)' 2>/dev/null)
if [ -n "$limits" ] && [ "$limits" != "[]" ]; then
    account=claude
    case "${CLAUDE_CONFIG_DIR%/}" in
        "" | "$HOME/.claude") ;;
        *) account=$(basename "$CLAUDE_CONFIG_DIR" | tr -c 'A-Za-z0-9._\n-' '-'); account=${account#.} ;;
    esac
    # プランの名前は、Claude Code が自分の設定に控えているものを使う
    plan=$(jq -r '.oauthAccount.planDisplayName // empty' "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" 2>/dev/null)
    dir="${AGENT_USAGE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/agent-usage}"
    file="$dir/$account.json"
    # 中身が変わったときだけ書く。書きかけを読まれないよう、別の名前で書いてから置き換える
    if [ "claude $plan $limits" != "$(jq -r '"\(.source // "") \(.plan // "") \(.windows | tojson)"' "$file" 2>/dev/null)" ]; then
        mkdir -p "$dir" &&
            jq -n -c --arg name "$account" --arg plan "$plan" --arg config "${CLAUDE_CONFIG_DIR:-}" \
                --argjson windows "$limits" \
                '{name: $name, source: "claude", updatedAt: now | floor, windows: $windows}
                 + (if $plan == "" then {} else {plan: $plan} end)
                 + (if $config == "" then {} else {configDir: $config} end)' > "$file.$$" 2>/dev/null &&
            mv -f "$file.$$" "$file"
    fi
fi

