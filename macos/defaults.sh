#!/bin/bash
# macOS の操作まわりの設定をそろえる。何度流しても同じ結果になる。途中で質問しない。
set -euo pipefail

usage() {
    cat <<'USAGE'
macOS の操作まわりの設定（キーボード、トラックパッド、Dock、Finder、メニューバー、ショートカット）をそろえる。
何度流しても同じ結果になる。画面で変えた値も、ここに書いた値へ戻す。

  ./macos/defaults.sh           入れる
  ./macos/defaults.sh --check   何も変えずに、違っている設定を並べる（あれば終了コード 1）

リポジトリを持たないユーザーには、標準入力から流せる。
  ssh <ユーザー>@<マシン> bash -s < macos/defaults.sh
USAGE
}

CHECK=0
case "${1:-}" in
    "") ;;
    --check) CHECK=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "不明な引数: $1" >&2; usage >&2; exit 2 ;;
esac

DIFFERS=0
CHANGED=0
RESTART=""   # 設定を読み直させるために起動し直すアプリ
RELOGIN=0    # ログインし直すまで効かない設定を変えたか

# 違いを 1 件数え、--check でなければ渡されたコマンドで直す
fix() { # 起動し直すアプリ（- はログインし直し） 表示名 コマンド...
    local app="$1" name="$2"; shift 2
    if [ "$CHECK" -eq 1 ]; then
        echo "differs $name"
        DIFFERS=$((DIFFERS + 1))
        return 0
    fi
    "$@"
    echo "changed $name"
    CHANGED=$((CHANGED + 1))
    if [ "$app" = "-" ]; then
        RELOGIN=1
    else
        case " $RESTART " in *" $app "*) ;; *) RESTART="$RESTART $app" ;; esac
    fi
}

# defaults read の出力から、書式の違い（空白、改行、引用符）を落とす
squash() { tr -d ' \n"'; }

# 設定を 1 つそろえる。ドメインの先頭に currentHost: を付けると、このマシンだけの設定になる
put() { # 起動し直すアプリ ドメイン キー 型（bool int float string array） 値...
    local app="$1" domain="$2" key="$3" type="$4"; shift 4
    local name="$domain $key" want have
    local host=()
    case "$domain" in currentHost:*) host=(-currentHost); domain="${domain#currentHost:}" ;; esac
    case "$type" in
        bool) if [ "$1" = true ]; then want=1; else want=0; fi ;;
        array) want="($(IFS=,; echo "$*"))" ;;
        *) want="$1" ;;
    esac
    want="$(printf '%s' "$want" | squash)"
    have="$(defaults ${host[@]+"${host[@]}"} read "$domain" "$key" 2>/dev/null | squash || true)"
    [ "$have" = "$want" ] && return 0
    fix "$app" "$name" defaults ${host[@]+"${host[@]}"} write "$domain" "$key" "-$type" "$@"
}

# システムのキーボードショートカットを 1 つ切る。割り当てられているキーは残す
hotkey_off() { # 番号 キーの文字コード キーコード 修飾キー
    local id="$1" have
    have="$(defaults export com.apple.symbolichotkeys - 2>/dev/null \
        | plutil -extract "AppleSymbolicHotKeys.$id.enabled" raw -o - - 2>/dev/null || true)"
    [ "$have" = "false" ] && return 0
    fix - "com.apple.symbolichotkeys $id" defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add "$id" \
        "<dict><key>enabled</key><false/><key>value</key><dict><key>parameters</key><array><integer>$2</integer><integer>$3</integer><integer>$4</integer></array><key>type</key><string>standard</string></dict></dict>"
}

G=NSGlobalDomain

# 言語と外観
put - $G AppleLanguages array en-JP ja-JP
put - $G AppleLocale string en_JP
put - $G AppleInterfaceStyle string Dark
put Finder $G AppleShowAllExtensions bool true

# キーボード。リピートはいちばん速く、リピートまではいちばん短く。F1 などは標準のファンクションキーとして使う
put - $G KeyRepeat int 2
put - $G InitialKeyRepeat int 15
put - $G com.apple.keyboard.fnState bool true

# トラックパッド。強めのクリックは使わない
put - $G com.apple.trackpad.scaling float 2
put - $G com.apple.trackpad.forceClick bool false
put - com.apple.AppleMultitouchTrackpad ForceSuppressed bool true
put - com.apple.AppleMultitouchTrackpad ActuateDetents int 0

# Dock。左に置いて隠し、小さくして、重ねたときだけ拡大する
put Dock com.apple.dock orientation string left
put Dock com.apple.dock autohide bool true
put Dock com.apple.dock tilesize int 22
put Dock com.apple.dock magnification bool true
put Dock com.apple.dock largesize int 48

# ウインドウ。壁紙のクリックでデスクトップを出さない。画面の端へのドラッグでタイルにしない
put Dock com.apple.WindowManager EnableStandardClickToShowDesktop bool false
put Dock com.apple.WindowManager EnableTilingByEdgeDrag bool false
put Dock com.apple.WindowManager EnableTopTilingByEdgeDrag bool false
put Dock com.apple.WindowManager EnableTiledWindowMargins bool false

# Finder。カラム表示、検索結果はリスト、新しいウインドウは「最近の項目」、ゴミ箱は 30 日で空にする
put Finder com.apple.finder FXPreferredViewStyle string clmv
put Finder com.apple.finder FXPreferredSearchViewStyle string Nlsv
put Finder com.apple.finder FXPreferredGroupBy string "Date Added"
put Finder com.apple.finder NewWindowTarget string PfAF
put Finder com.apple.finder FXRemoveOldTrashItems bool true

# メニューバー。時計はアナログにして日付と曜日を出さない（日付は Itsycal で見る）。Spotlight のアイコンを出さない
put ControlCenter com.apple.menuextra.clock IsAnalog bool true
put ControlCenter com.apple.menuextra.clock ShowDate int 2
put ControlCenter com.apple.menuextra.clock ShowDayOfWeek bool false
put ControlCenter currentHost:com.apple.Spotlight MenuItemHidden bool true

# スクリーンショットは ~/Pictures/Screenshots にファイルで残す
[ "$CHECK" -eq 1 ] || mkdir -p "$HOME/Pictures/Screenshots"
put SystemUIServer com.apple.screencapture location string "~/Pictures/Screenshots"
put SystemUIServer com.apple.screencapture location-screenshot string "~/Pictures/Screenshots"
put SystemUIServer com.apple.screencapture location-screenrecording string "~/Pictures/Screenshots"
put SystemUIServer com.apple.screencapture target string file

# ショートカット。Control+Space は Raycast に、Command+Space はアプリに渡す
# （入力ソースの切り替えは Karabiner-Elements の英数とかなで行い、Spotlight は使わない）
hotkey_off 60 32 49 262144    # 前の入力ソースを選ぶ（Control+Space）
hotkey_off 61 32 49 786432    # 次の入力ソースを選ぶ（Control+Option+Space）
hotkey_off 64 32 49 1048576   # Spotlight 検索を開く（Command+Space）
hotkey_off 65 32 49 1572864   # Finder の検索ウインドウを開く（Command+Option+Space）

if [ "$CHECK" -eq 1 ]; then
    if [ "$DIFFERS" -gt 0 ]; then
        echo "違っている設定 ${DIFFERS} 件"
        exit 1
    fi
    echo "すべてそろっている"
    exit 0
fi

for app in $RESTART; do
    # 動いていないアプリ（画面にログインしていないときなど）は、次に起動したときに読む
    killall "$app" 2>/dev/null || true
done
if [ "$CHANGED" -eq 0 ]; then
    echo "すべてそろっている"
else
    echo "変えた設定 ${CHANGED} 件"
    [ "$RELOGIN" -eq 0 ] || echo "言語、キーボード、トラックパッド、ショートカットの変更は、ログインし直すと効く"
fi
