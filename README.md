# .dotfiles

tachibanayu24 の個人用の設定ファイル。コマンド 1 つで新しい Mac に入る。

## セットアップ

新しい Mac では、次の 1 行で Homebrew の導入からリンクの作成までを行う。

```bash
curl -fsSL https://raw.githubusercontent.com/tachibanayu24/.dotfiles/master/install.sh | bash -s -- --profile macbook
```

リポジトリが手元にあるときは、その中の `install.sh` を流す。

```bash
./install.sh                   # 前回と同じプロファイル（初回は macbook）
./install.sh --profile server  # 画面のない常駐機向け
./install.sh --no-brew         # Homebrew とパッケージの導入を飛ばす
./install.sh --dry-run         # 何をするかだけ表示する
```

`install.sh` は途中で質問せず、何度流しても同じ結果になる。リンク先に既にファイルがあるときは消さずに `~/.dotfiles-backup/<日時>/` へ退避する。

## プロファイル

機械の種類で入れるものを切り替える。選んだプロファイルは `~/.config/dotfiles/profile` に記録され、次回からは指定しなくてよい。

| | macbook | server |
|---|---|---|
| zsh、Git、Neovim の設定 | 入る | 入る |
| 共通の CLI（`Brewfile`） | 入る | 入る |
| フォントと GUI アプリ（`Brewfile.macbook`） | 入る | 入らない |
| Ghostty、Karabiner-Elements、VSCode の設定と拡張 | 入る | 入らない |
| `zsh/macbook.zsh`（Claude Code のエイリアス、iOS と Android のビルド環境） | 入る | 入らない |
| `Brewfile.server`、`zsh/server.zsh` | 入らない | 入る |

## 構成

| 場所 | 中身 |
|---|---|
| `install.sh` | セットアップの入口 |
| `.zshrc`、`.zimrc`、`.tachibanayu24.zsh-theme` | zsh（ZIM Framework）の設定とプロンプト |
| `zsh/<profile>.zsh` | プロファイルごとの zsh の設定 |
| `.gitconfig` | Git の設定とエイリアス |
| `Brewfile`、`Brewfile.<profile>` | Homebrew で入れるもの |
| `nvim/` | Neovim の設定（kickstart.nvim が土台） |
| `ghostty/`、`karabiner/`、`vscode/` | 各アプリの設定 |
| `scripts/test.sh` | 一時ディレクトリを HOME にして `install.sh` を検査する |

## この機械だけの設定

Git で管理したくない設定は `~/.zshrc.local` に書く。`.zshrc` が最後に読み込む。ツールのインストーラーが `~/.zshrc` に追記した行は、リポジトリの `.zshrc` に差分として現れるので、残すものは該当の節に整理し、この機械だけのものは `~/.zshrc.local` に移す。

## 誤操作の防止

`.zshrc` は、次のコマンドを実行前に止める。実行したいときは先頭に `\` を付ける。

- `git push origin main` など、保護したいブランチへの直接の push
- ルートやホームを丸ごと消す `rm -r`
- `code /` や打ち間違いでの VSCode の起動

## 注意

Karabiner-Elements は、アプリから設定を変えるとリンクを実ファイルに置き換える。変更をリポジトリに取り込むには、ファイルをコピーしてからリンクを張り直す。

```bash
cp ~/.config/karabiner/karabiner.json karabiner/karabiner.json
./install.sh --no-brew
```

Neovim のプラグインは初回の起動時に入る。入り終わったら `:checkhealth` で確かめる。

## 検査

```bash
./scripts/test.sh
```

手元の設定には触れない。同じ検査が GitHub Actions でも走る。
