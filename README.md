# ai-usage-tray

Claude Code と Codex CLI の使用率(5時間枠・週間枠)を、Windows のタスクトレイに常駐表示するツールです。
Claude Code や Codex を開いていなくても、今どれくらい使っているか、いつリセットされるかを確認できます。

> **非公式ツールです。** Anthropic・OpenAI とは関係のない個人のツールで、両社の承認・保証は受けていません。
> Claude および Claude Code は Anthropic の商標、Codex および ChatGPT は OpenAI の商標です。

## 表示

- トレイアイコン: 5時間枠と週間枠のうち逼迫している方の使用率を、緑(60%未満)/黄(60〜85%)/赤(85%超)で示します。
  取得できないときはグレーです。
- 複数アカウントのときは、アイコンの中央にアカウントの英字ラベル(`CO`=company、`CL`=client、`CX`=codex など)を出し、
  下部の 2 本のバー(上=5時間枠、下=週間枠)で使用率を示します。
- ツールチップ: `5h 14% → 22:30 | 週 41% → 9/28 16:00`(リセット時刻はローカル時刻)
- 右クリック: 詳細(5時間枠・週間枠・モデル別の週間枠)、今すぐ更新、使用状況のページを開く、終了
- 通知: 使用率が 80% / 95% を超えたときに 1 回だけ通知します。
- 取得に失敗したときや PC の再起動直後は、前回取れた数字を `(HH:mm時点)` 付きで表示します。
  アイコンのバーはグレーになり、リセット時刻を過ぎた枠は「リセット済」と表示します。

## 仕組み

このツールは、公式の CLI を利用者本人のログイン状態のまま実行し、その出力を読むだけです。

| 対象 | 取得方法 |
|---|---|
| Claude Code | `claude -p /usage --output-format json --no-session-persistence --strict-mcp-config` を実行し、出力の `Current session` / `Current week` の行を読む |
| Codex CLI | `codex app-server --stdio` を起動し、JSON-RPC の `account/rateLimits/read` を 1 回呼んで終了する |

- `/usage` は Claude Code のローカルコマンドなので、モデルは呼ばれず、使用量は増えません。
- このツールは **認証情報のファイルを開かず、トークンを読んだり保存・送信したりしません。**
  アカウントの判定はファイルの有無だけで行います。認証とトークンの更新は Claude Code / Codex 本体が行います。
- このツール自身は外部と HTTP 通信をしません。通信するのは、実行した Claude Code / Codex 本体だけです。
- 取得した使用率とリセット時刻は `%LOCALAPPDATA%\ai-usage-tray\<アカウント名>.json` に保存します(前回値の表示用)。

## 必要なもの

- Windows 10 / 11
- PowerShell 7 (`pwsh`)
- [Claude Code](https://code.claude.com/) にサブスクリプション(Pro / Max / Team など)でログイン済みであること
- (任意)[Codex CLI](https://github.com/openai/codex) に ChatGPT アカウントでログイン済みであること

## 導入

```powershell
# 試しに起動する(このターミナルを閉じるとトレイも終了します)
pwsh -NoProfile -File ai-usage-tray.ps1

# ログオン時の自動起動を登録する
pwsh -NoProfile -File install-startup.ps1

# 登録したショートカットで今すぐ常駐させる(ターミナルを閉じても終了しません)
explorer.exe "$([Environment]::GetFolderPath('Startup'))\AiUsageTray.lnk"

# 自動起動を解除する
pwsh -NoProfile -File install-startup.ps1 -Uninstall
```

- スタートアップには `conhost.exe --headless pwsh ...` の形で登録します。既定のターミナルが Windows Terminal だと、
  pwsh を直接起動したときにウィンドウが出て(`-WindowStyle Hidden` でも隠れません)、それを閉じるとトレイも終了するためです。
- スタートアップフォルダの項目は、Windows が他の常駐アプリを 1 件ずつ起動し終えてから起動します。
  常駐アプリが多いと、ログオンからトレイに出るまで 10 分近くかかることがあります。

### パラメータ(いずれも任意)

| パラメータ | 既定値 | 内容 |
|---|---|---|
| `-PollMinutes` | `10`(下限 5) | 取得の間隔(分) |
| `-NotifyThresholds` | `80,95` | 通知する使用率(%) |
| `-NoCodex` | なし | Codex の表示を無効にする |
| `-Profiles` | 自動検出 | 表示するアカウントを明示する。例: `@(@{Name='company';ConfigDir='C:\Users\me\.claude-profiles\company'}, @{Name='codex';Provider='codex'})` |

## 複数アカウント

`CLAUDE_CONFIG_DIR` でアカウントを使い分けていて、その設定ディレクトリを `%USERPROFILE%\.claude-profiles\<名前>\` に置いている場合、
ログイン済みのディレクトリ(`.credentials.json` があるもの)ごとにアイコンを 1 つずつ表示します。
`.claude-profiles` が無い場合は、既定の `%USERPROFILE%\.claude` のアカウントを 1 つ表示します。

`%USERPROFILE%\.codex\auth.json` があれば、Codex のアイコンを追加します。

## 注意事項

- **出力の書式に依存しています。** `claude /usage` の出力は人が読むためのテキストで、仕様として公開された API ではありません。
  Claude Code の更新で書式が変わると読めなくなり、アイコンはグレー、ツールチップは前回値とエラー文の表示になります。
  `codex app-server` の `account/rateLimits/read` も、Codex の更新で変わることがあります。
- **取得のたびに Claude Code が起動します。** 1 回あたり 10〜30 秒ほど CPU を使うため、既定の取得間隔は 10 分です。
  アカウントが複数あるときは、同時に起動しないよう初回の取得を 20 秒ずつずらします。
- **利用規約は利用者の責任で確認してください。** このツールは公式 CLI を本人のログインで実行するだけで、
  認証情報を読み書き・送信することはありません。ただし、Claude Code・Codex・各サブスクリプションをどう使うかは、
  利用者と Anthropic / OpenAI との規約に従います。特に、Team / Enterprise などの組織アカウントでは、組織の方針も確認してください。
- 表示される数字は、実行時点で CLI が報告した値です。請求額や上限の正確さは保証しません。

## テスト

```powershell
Invoke-Pester -Path tests -Output Detailed   # Pester 5 が必要
```

設計の詳細は [docs/design.md](docs/design.md) を参照してください。

## ライセンス

[MIT](LICENSE)
