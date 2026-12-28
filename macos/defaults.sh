#!/bin/bash
# macOS の操作に関する設定を統一する。何度実行しても同じ結果になる。途中で質問しない。
set -euo pipefail

usage() {
    cat <<'USAGE'
macOS の操作に関する設定（キーボード、トラックパッド、Dock、Finder、メニューバー、ショートカット）を統一します。
何度実行しても同じ結果になります。システム設定の画面で変更した値も、このスクリプトに書いた値へ戻します。

  ./macos/defaults.sh           設定を適用する
  ./macos/defaults.sh --check   何も変更せずに、スクリプトの値と異なる設定を一覧表示する（あれば終了コード 1）

リポジトリを持たないユーザーには、標準入力から適用できます。
  ssh <ユーザー>@<マシン> bash -s < macos/defaults.sh
USAGE
}

CHECK=0
case "${1:-}" in
    "") ;;
    --check) CHECK=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "不明な引数です: $1" >&2; usage >&2; exit 2 ;;
esac

DIFFERS=0
CHANGED=0
RESTART=""   # 設定を再読み込みさせるために再起動するアプリ
RELOGIN=0    # 再ログインするまで反映されない設定を変更したか

# 値の異なる設定を 1 件数え、--check でなければ渡されたコマンドで修正する
fix() { # 再起動するアプリ（- は再ログインが必要） 表示名 コマンド...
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

# defaults read の出力から、書式の違いになる文字（空白、改行、引用符）を取り除く
squash() { tr -d ' \n"'; }

# 設定を 1 つ適用する。ドメインの先頭に currentHost: を付けると、このマシン固有の設定になる
put() { # 再起動するアプリ ドメイン キー 型（bool int float string array） 値...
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

# システムのキーボードショートカットを 1 つ無効にする。割り当てられているキーは残す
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

# キーボード。キーのリピート速度は最速、リピート開始までの時間は最短にする。F1 などは標準のファンクションキーとして使う
put - $G KeyRepeat int 2
put - $G InitialKeyRepeat int 15
put - $G com.apple.keyboard.fnState bool true

# トラックパッド。強めのクリックは使わない
put - $G com.apple.trackpad.scaling float 2
put - $G com.apple.trackpad.forceClick bool false
put - com.apple.AppleMultitouchTrackpad ForceSuppressed bool true
put - com.apple.AppleMultitouchTrackpad ActuateDetents int 0

# Dock。左に配置して自動的に隠し、小さくして、ポインタを重ねたときだけ拡大する
put Dock com.apple.dock orientation string left
put Dock com.apple.dock autohide bool true
put Dock com.apple.dock tilesize int 22
put Dock com.apple.dock magnification bool true
put Dock com.apple.dock largesize int 48

# ウインドウ。壁紙をクリックしてもデスクトップを表示しない。画面の端へドラッグしてもタイル表示にしない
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

# メニューバー。時計はアナログにして日付と曜日を表示しない（日付は Itsycal で確認する）。Spotlight のアイコンを表示しない
put ControlCenter com.apple.menuextra.clock IsAnalog bool true
put ControlCenter com.apple.menuextra.clock ShowDate int 2
put ControlCenter com.apple.menuextra.clock ShowDayOfWeek bool false
put ControlCenter currentHost:com.apple.Spotlight MenuItemHidden bool true

# スクリーンショットは ~/Pictures/Screenshots にファイルで保存する
[ "$CHECK" -eq 1 ] || mkdir -p "$HOME/Pictures/Screenshots"
put SystemUIServer com.apple.screencapture location string "~/Pictures/Screenshots"
put SystemUIServer com.apple.screencapture location-screenshot string "~/Pictures/Screenshots"
put SystemUIServer com.apple.screencapture location-screenrecording string "~/Pictures/Screenshots"
put SystemUIServer com.apple.screencapture target string file

# ショートカット。Control+Space は Raycast に割り当て、Command+Space はアプリ側で使えるようにする
# （入力ソースの切り替えは Karabiner-Elements の英数とかなで行い、Spotlight は使わない）
hotkey_off 60 32 49 262144    # 前の入力ソースを選ぶ（Control+Space）
hotkey_off 61 32 49 786432    # 次の入力ソースを選ぶ（Control+Option+Space）
hotkey_off 64 32 49 1048576   # Spotlight 検索を開く（Command+Space）
hotkey_off 65 32 49 1572864   # Finder の検索ウインドウを開く（Command+Option+Space）

if [ "$CHECK" -eq 1 ]; then
    if [ "$DIFFERS" -gt 0 ]; then
        echo "スクリプトの値と異なる設定が ${DIFFERS} 件あります"
        exit 1
    fi
    echo "すべての設定がスクリプトの値と一致しています"
    exit 0
fi

for app in $RESTART; do
    # 起動していないアプリ（画面にログインしていないときなど）は、次に起動したときに設定を読み込む
    killall "$app" 2>/dev/null || true
done
if [ "$CHANGED" -eq 0 ]; then
    echo "すべての設定がスクリプトの値と一致しています"
else
    echo "設定を ${CHANGED} 件変更しました"
    [ "$RELOGIN" -eq 0 ] || echo "言語、キーボード、トラックパッド、ショートカットの変更は、再ログイン後に反映されます"
fi
