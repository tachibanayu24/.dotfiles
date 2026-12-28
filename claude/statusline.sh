#!/bin/bash
# 落ち着いた配色のステータスライン
input=$(cat)
cwd=$(echo "$input" | jq -r '.workspace.current_dir // .cwd')
model=$(echo "$input" | jq -r '.model.display_name // "Claude"')
dir=$(basename "$cwd")
branch=$(git -C "$cwd" branch --show-current 2>/dev/null)

sep="\033[38;5;240m · \033[0m"
# SSH の接続先では、ホスト名のバッジを先頭に表示する（手元のマシンのセッションと見分けるため。色はシェルのプロンプトと同じ）
[ -n "$SSH_CONNECTION" ] && printf "\033[48;2;125;207;255m\033[38;2;26;27;38m\033[1m %s \033[0m " "$(hostname -s)"
printf "\033[38;5;180m%s\033[0m" "$model"
printf "%b\033[38;5;109m %s\033[0m" "$sep" "$dir"
[ -n "$branch" ] && printf "%b\033[38;5;108m %s\033[0m" "$sep" "$branch"

# cmux の中で実行しているときは、コンテキストの使用率をサイドバーの進捗バーにも表示する。
# どのワークスペースのセッションが上限に近いかを、ワークスペースを開かずに見分けるため
if [ -n "$CMUX_WORKSPACE_ID" ] && command -v cmux >/dev/null 2>&1; then
    used=$(echo "$input" | jq -r '.context_window.used_percentage // empty' 2>/dev/null)
    used=${used%.*}
    # ステータスラインは頻繁に描き直される。値が変わったときだけ cmux を呼ぶ
    memo="${TMPDIR:-/tmp}/claude-statusline-context-$CMUX_WORKSPACE_ID"
    if [ -n "$used" ] && [ "$used" != "$(cat "$memo" 2>/dev/null)" ]; then
        fraction=$(awk -v p="$used" 'BEGIN { if (p > 100) p = 100; if (p < 0) p = 0; printf "%.2f", p / 100 }')
        # 表示を待たせないよう、バックグラウンドで送信する。送信できたときだけ値を記録する（失敗したら、次の再描画で再試行する）
        (cmux set-progress "$fraction" --label "context ${used}%" >/dev/null 2>&1 && echo "$used" > "$memo") &
    fi
fi

# 内容が変わったときだけ、$1 のファイルを $2 の内容で置き換える。$3 を付けると、その分数より古ければ更新時刻を新しくする。
# 書き込み途中のファイルを読まれないよう、別の名前で書いてから置き換える
write_if_changed() {
    if [ "$2" = "$(cat "$1" 2>/dev/null)" ]; then
        [ -n "${3:-}" ] && [ -n "$(find "$1" -mmin "+$3" 2>/dev/null)" ] && touch "$1"
        return 0
    fi
    mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1.$$" 2>/dev/null && mv -f "$1.$$" "$1"
}

# セッションごとの情報（コンテキストの使用量、ブランチ、タイトル）を、キャッシュディレクトリのファイルに書き込む。
# セッションの状況を表示する画面がこのファイルを読む。コンテキストの大きさ（20 万か 100 万か）も、同じワークスペースに
# 並んだ別のセッションも取り違えないよう、Claude Code 自身が数えた値をセッションごとに保存する
session=$(echo "$input" | jq -r '.session_id // empty' 2>/dev/null | tr -cd 'A-Za-z0-9._-')
if [ -n "$session" ]; then
    record=$(echo "$input" | jq -c --arg branch "$branch" '
        {contextTokens: .context_window.total_input_tokens, contextSize: .context_window.context_window_size,
         contextUsed: .context_window.used_percentage, title: .session_name, transcriptPath: .transcript_path,
         branch: (if $branch == "" then null else $branch end)}
        | with_entries(select(.value != null))' 2>/dev/null)
    [ -n "$record" ] && [ "$record" != "{}" ] &&
        write_if_changed "${AGENT_BOARD_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/agent-board}/sessions/$session.json" "$record"
fi

# 利用枠（5 時間や 7 日の使用率と、リセットされる時刻）が分かるときは、キャッシュディレクトリのファイルに書き込む。
# 利用枠を表示する画面がこのファイルを読んで、どのアカウントがあるかを把握し、問い合わせられないときの数値にも使う。
# 1 契約につき 1 ファイルで、設定ディレクトリを分けて複数のアカウントを使うときは、設定ディレクトリの名前で区別する
limits=$(echo "$input" | jq -c '
    [(.rate_limits // {}) | to_entries[]
     | select(.key == "five_hour" or .key == "seven_day")
     | select((.value | type) == "object" and .value.used_percentage != null)
     | {label: {five_hour: "5h", seven_day: "7d"}[.key],
        used: (.value.used_percentage | floor), resetsAt: (.value.resets_at // 0)}]
    | sort_by(.resetsAt)' 2>/dev/null)
if [ -n "$limits" ] && [ "$limits" != "[]" ]; then
    account=claude
    case "${CLAUDE_CONFIG_DIR%/}" in
        "" | "$HOME/.claude") ;;
        *)
            account=$(basename "$CLAUDE_CONFIG_DIR" | tr -c 'A-Za-z0-9._\n-' '-')
            account=${account#.}
            # 別の場所にある同じ名前の設定ディレクトリが、既定のアカウントのファイルを上書きしないようにする
            [ "$account" = claude ] && account="claude-$(printf '%s' "$CLAUDE_CONFIG_DIR" | cksum | cut -d' ' -f1)"
            ;;
    esac
    # プランの名前は、Claude Code が自分の設定ファイルに保存しているものを使う
    plan=$(jq -r '.oauthAccount.planDisplayName // empty' "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" 2>/dev/null)
    file="${AGENT_USAGE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/agent-usage}/$account.json"
    record=$(jq -n -c --arg name "$account" --arg plan "$plan" --arg config "${CLAUDE_CONFIG_DIR:-}" \
        --argjson windows "$limits" \
        '{name: $name, source: "claude", windows: $windows}
         + (if $plan == "" then {} else {plan: $plan} end)
         + (if $config == "" then {} else {configDir: $config} end)' 2>/dev/null)
    # 数値を取得した時刻は、ファイルの更新時刻で分かる。同じ数値でも 5 分おきには更新時刻を新しくする
    [ -n "$record" ] && write_if_changed "$file" "$record" 5
fi
