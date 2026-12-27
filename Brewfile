# Brewfile（どのマシンにも入れる CLI と、画面なしでも使うアプリ）
# install.sh がこのファイルを流し、--headless でなければ Brewfile.desktop も流す

# CLI Tools
brew "git"
brew "neovim"
brew "bat"              # cat の代替
brew "eza"              # ls / tree の代替 (--git で git status マーカー付き)
# brew "rbenv"            # Ruby バージョン管理
# brew "pyenv"            # Python バージョン管理
brew "zimfw"            # Zsh フレームワーク
brew "mise"             # 言語とツールのバージョン管理（.zshrc が有効化する）。terraform はここで入れる（Homebrew では、信頼の操作が要る外部の tap にしか無い）
brew "ripgrep"          # Neovim の検索（telescope）が使う
brew "curl"
brew "wget"

# Development Tools
brew "docker"
brew "docker-compose"
brew "gh"               # GitHub CLI
brew "n"                # Node.js のバージョン管理
brew "pnpm"             # Node.js のパッケージ管理
brew "awscli"           # AWS CLI
brew "cloud-sql-proxy"  # 手元から Cloud SQL へつなぐ
cask "ngrok"            # ローカルのサーバーを外に公開する
brew "uv"               # Python のツールとスクリプトの実行
cask "blender"          # 3D の書き出し。画面なしでも blender -b で使う
brew "gitleaks"         # コミットに認証情報が混ざっていないかの検査
brew "direnv"           # ディレクトリごとの環境変数
brew "deno"             # TypeScript のスクリプトの実行
cask "gcloud-cli"       # Google Cloud CLI（cloud-sql-proxy の認証にも使う）
cask "azure-cli"        # Azure CLI（Homebrew が formula から cask に移した）

# Useful Tools
brew "jq"               # JSON processor
brew "rclone"           # クラウドストレージとの同期
brew "ffmpeg"           # 動画と音声の変換
brew "yt-dlp"           # 動画の取得
brew "poppler"          # PDF の変換と文字の取り出し（pdftotext、pdftoppm）
brew "librsvg"          # SVG から画像への変換（rsvg-convert）
brew "portaudio"        # Python から音声を扱うライブラリが使う
brew "tree"
