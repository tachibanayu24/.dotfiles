# 手元で使う機械（MacBook）だけに入れる設定。install.sh --profile macbook で読み込まれる。

# Claude Code
alias claude-yolo='claude --dangerously-skip-permissions'

# iOS と Android のビルド環境
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi
if [[ -d "$HOME/Library/Android/sdk" ]]; then
  export ANDROID_HOME="$HOME/Library/Android/sdk"
  export ANDROID_SDK_ROOT="$ANDROID_HOME"
  path+=("$ANDROID_HOME/emulator" "$ANDROID_HOME/platform-tools")
fi
