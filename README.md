# ai-usage-tray

Claude Code と Codex CLI の使用率(5時間枠・週間枠)を、Windows のタスクトレイに常駐表示するツールです。
Claude Code や Codex を開いていなくても、今どれくらい使っているか、いつリセットされるかを確認できます。

> **非公式ツールです。** Anthropic・OpenAI とは関係のない個人のツールで、両社の承認・保証は受けていません。
> Claude および Claude Code は Anthropic の商標、Codex および ChatGPT は OpenAI の商標です。

## AI エージェントに導入を任せる

Claude Code や Codex などの AI エージェントに、次の文をそのまま渡してください。

```text
https://github.com/HasegawaMasahide/ai-usage-tray を導入してください。
リポジトリを取得したら、まず AGENTS.md を最後まで読み、その手順どおりに進めてください。
```

**AI エージェントへ:** 導入・更新・削除の手順、やってはいけないこと、成否の判定方法は [AGENTS.md](AGENTS.md) にまとめてあります。この README は人向けの概要です。作業の前に、取得したリポジトリの `AGENTS.md` を全文読んでください(Web の要約では手順が欠けることがあります)。

## 表示

- トレイアイコン: 5時間枠・週間枠・モデル別の週間枠(Fable など)のうち、いちばん逼迫している枠の使用率を、
  緑(60%未満)/黄(60〜85%)/赤(85%超)で示します。取得できないときはグレーです。
- 複数アカウントのときは、アイコンの中央にアカウントの英字ラベル(`CO`=company、`CL`=client、`CX`=codex など)を出し、
  下部のバーで使用率を示します。上から 5時間枠、週間枠、モデル別の週間枠です。3 本目はモデル別の枠がある
  アカウントだけに出し、枠が複数あるときはいちばん逼迫しているものを示します。
- ツールチップ: 1 枠 1 行で、使用率とリセット時刻(ローカル時刻)の位置を揃えて出します。

  ```text
  [company]
  5時間    14% → 22:30
  週間     41% → 9/28 16:00
  Fable    15% → 9/28 16:00
  ```

- 右クリック: 詳細(5時間枠・週間枠・モデル別の週間枠)、今すぐ更新、使用状況のページを開く、終了
- 通知: 使用率が 80% / 95% を超えたときに 1 回だけ通知します。モデル別の週間枠も対象です。
- 取得に失敗したときや PC の再起動直後は、前回取れた数字を `(HH:mm時点)` 付きで表示します。
  アイコンのバーはグレーになり、リセット時刻を過ぎた枠は「リセット済」と表示します。

アイコンが見当たらないときは、タスクバー右端の `^`(隠れているインジケーター)の中を見てください。
そこからタスクバーへドラッグすると、常に表示されるようになります。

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
- 取得した使用率とリセット時刻は `%LOCALAPPDATA%\ai-usage-tray\` に保存します(前回値の表示用。
  Claude は `claude-<アカウント名>.json`、Codex は `codex.json`)。

## 必要なもの

- Windows 10 / 11
- PowerShell 7 (`pwsh`)
- [Claude Code](https://code.claude.com/) にサブスクリプション(Pro / Max / Team など)でログイン済みであること
- (任意)[Codex CLI](https://github.com/openai/codex) に ChatGPT アカウントでログイン済みであること

## 導入

消えない場所に取得してから、次の 3 つを順に実行します。`<DIR>` は取得した場所です。

```powershell
git clone https://github.com/HasegawaMasahide/ai-usage-tray.git "<DIR>"

# 1. 前提の点検(Claude のアカウント 1 つにつき 10〜30 秒かかります)
pwsh -NoProfile -File "<DIR>\doctor.ps1" -Check Prerequisites

# 2. ログオン時の自動起動を登録し、その場で常駐を始める
pwsh -NoProfile -File "<DIR>\install-startup.ps1" -Start

# 3. 導入後の点検(最初の取得が終わるまで、最長 4 分待ちます)
pwsh -NoProfile -File "<DIR>\doctor.ps1" -Check Installation
```

どのコマンドも、成功すれば最終行に `RESULT: OK`、失敗すれば `RESULT: NG` を出します。
`doctor.ps1` が `NG` を出した項目の意味と対処は、[AGENTS.md の「点検項目と対処」](AGENTS.md#点検項目と対処)にあります。

`ai-usage-tray.ps1` は常駐するプログラムなので、直接実行すると終了するまでターミナルが戻りません
(そのターミナルを閉じるとトレイも終了します)。常駐させるときは `install-startup.ps1 -Start` を使ってください。

### 指定できること

指定は `install-startup.ps1` に渡します。ショートカットに書き込まれ、以後の起動で毎回使われます。
今回渡さなかった項目は前回の指定を引き継ぐので、変えたい項目だけを付けて実行し直せば済みます。
指定を取り消して既定に戻すときは `-Reset` を付けます。

| 指定 | 既定 | 内容 |
|---|---|---|
| `-PollMinutes 15` | 10 | 取得の間隔(分)。5 以上 |
| `-NotifyThresholds 80,95` | 80,95 | 通知を出す使用率(%) |
| `-NoCodex` | なし | Codex を表示しない |
| `-ClaudeProfile "work=D:\claude\work,home=C:\Users\alice\.claude"` | 自動検出 | 表示する Claude のアカウントを `名前=設定ディレクトリ` で指定する |

例: `pwsh -NoProfile -File "<DIR>\install-startup.ps1" -Start -PollMinutes 15 -NoCodex`

### 更新と削除

```powershell
# 更新(前回の指定は自動で引き継がれます)
git -C "<DIR>" pull
pwsh -NoProfile -File "<DIR>\install-startup.ps1" -Start

# 削除(常駐を止め、自動起動の登録を外します)
pwsh -NoProfile -File "<DIR>\install-startup.ps1" -Uninstall
```

削除したあとは、`<DIR>` と `%LOCALAPPDATA%\ai-usage-tray` を消せば何も残りません。

## 複数アカウント

`CLAUDE_CONFIG_DIR` でアカウントを使い分けていて、その設定ディレクトリを `%USERPROFILE%\.claude-profiles\<名前>\` に置いている場合、
ログイン済みのディレクトリ(`.credentials.json` があるもの)ごとにアイコンを 1 つずつ表示します。
`.claude-profiles` が無い場合は、既定の `%USERPROFILE%\.claude` のアカウントを 1 つ表示します。
設定ディレクトリを別の場所に置いている場合は、`-ClaudeProfile` で指定してください。

`%USERPROFILE%\.codex\auth.json` があれば、Codex のアイコンを追加します(Codex は 1 アカウントだけです)。

### 名前とアイコンの文字

- アカウントの名前は、フォルダ名(自動検出)または `-ClaudeProfile` の `=` の左側です。ツールチップの 1 行目に `[名前]` と出ます。
- アイコンの文字は、名前の先頭 2 文字を大文字にしたものです(`company` → `CO`)。Codex は常に `CX` です。
- 先頭 2 文字が同じアカウントが複数あるときは、重なったものだけが「先頭 1 文字 + 連番」になります
  (`work`、`work2`、`workshop` → `W1`、`W2`、`W3`)。どのアイコンがどのアカウントかは、ツールチップか
  `doctor.ps1` の `icon=` で確かめられます。
- 名前は英数字を勧めます。日本語などの名前でも動きますが、アイコンの文字は小さすぎて読めません。
- アカウントの数に決まった上限はありません。ただし、Claude のアカウント 1 つにつき、取得のたびに `claude` が 1 回起動します。
  `-ClaudeProfile` で指定できるのは、ショートカットの引数が 1023 文字に収まる範囲(パスの長さによります。目安は 12〜18 個)までです。

## 注意事項

- **出力の書式に依存しています。** `claude /usage` の出力は人が読むためのテキストで、仕様として公開された API ではありません。
  Claude Code の更新で書式が変わると読めなくなり、アイコンはグレー、ツールチップは前回値とエラー文の表示になります。
  `codex app-server` の `account/rateLimits/read` も、Codex の更新で変わることがあります。
- **取得のたびに Claude Code が起動します。** 1 回あたり 10〜30 秒ほど CPU を使うため、既定の取得間隔は 10 分です。
  アカウントが複数あるときは、同時に起動しないよう初回の取得を 20 秒ずつずらします。
- **スタートアップは遅れて起動することがあります。** Windows は常駐アプリを 1 件ずつ起動するので、
  常駐アプリが多いと、ログオンからトレイに出るまで 10 分近くかかることがあります。
- **ウィンドウを出さずに起動します。** スタートアップには `conhost.exe --headless pwsh ...` の形で登録します。
  既定のターミナルが Windows Terminal だと、pwsh を直接起動したときにウィンドウが出て、それを閉じるとトレイも終了するためです。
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
