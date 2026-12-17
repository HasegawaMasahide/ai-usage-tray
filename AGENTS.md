# AGENTS.md

AI エージェント向けの手順書です。ユーザーに代わって ai-usage-tray を導入・更新・削除するとき、またはこのリポジトリを変更するときは、作業の前にこのファイルを最後まで読んでください。

ai-usage-tray は、Claude Code と Codex CLI の使用率を Windows のタスクトレイに表示する常駐ツールです。

## 守ること

1. **`ai-usage-tray.ps1` を直接実行しない。** 常駐するプログラムなので、実行したコマンドが終了せず、あなたのシェルが止まります。常駐の開始・入れ直しは必ず `install-startup.ps1 -Start` で行います。
2. **認証情報のファイルを開かない。** `.credentials.json` と `auth.json` は、読む・表示する・コピーする・書き換えるのすべてを行いません。存在の確認(`Test-Path`)だけにします。ログインの状態は `doctor.ps1` が調べます。
3. **`claude -p` に `/usage` 以外を渡さない。** 動作確認のつもりで文章を渡すと、ユーザーの使用量を消費します。確認は `doctor.ps1` に任せます。
4. **ユーザーの代わりにログインしない。** Claude Code や Codex が未ログインなら、ユーザーにログインを頼んで作業を止めます。
5. **一時ディレクトリに置かない。** 自動起動のショートカットは本体の絶対パスを持ちます。消える場所に置くと、次のログオンから起動しなくなります。
6. **成否は終了コードと最終行で判断する。** `install-startup.ps1` と `doctor.ps1` は、成功なら終了コード 0 で最終行が `RESULT: OK`、失敗なら終了コード 1 で最終行が `RESULT: NG` です。途中の日本語の文は、文字化けしていても判定に影響しません。
7. **コマンドは 1 つずつ順に実行する。** 前のコマンドが終わり、`RESULT: OK` を確かめてから次のコマンドを実行します。複数のコマンドを同時に(並列で)実行しません。常駐の入れ直しが終わる前に点検が走ると、古い状態を見て誤った結果になります。

## 前提

- Windows 10 / 11 専用です。それ以外の OS なら、導入できないことをユーザーに伝えて止めます。WSL の中だけに Claude Code を入れている環境も対象外です。
- すべてのコマンドは PowerShell 7 (`pwsh`) で実行します。Windows PowerShell 5.1 (`powershell.exe`) では動きません。
- 下のコマンドの `<DIR>` は、導入先の絶対パスに置き換えます(例: `C:\Users\alice\tools\ai-usage-tray`)。シェルの変数は呼び出しをまたいで残らないことがあるので、毎回絶対パスをそのまま書きます。

## 導入の手順

### 1. 道具を確かめる

```powershell
pwsh --version
git --version
```

- `pwsh` が無い、または 7 未満: ユーザーの了承を得てから `winget install --id Microsoft.PowerShell -e` で入れます。
- `git` が無い: ユーザーの了承を得てから `winget install --id Git.Git -e` で入れます。

### 2. 置き場所を決めて取得する

ユーザーが場所を指定していなければ `%USERPROFILE%\tools\ai-usage-tray` を使います。すでに取得済みなら、その場所をそのまま `<DIR>` として使い、取得は飛ばします。

```powershell
git clone https://github.com/HasegawaMasahide/ai-usage-tray.git "<DIR>"
```

ZIP でのダウンロードは使いません(ファイルに「インターネットから取得」の印が付き、実行ポリシーに止められることがあります)。

### 3. 前提を点検する

```powershell
pwsh -NoProfile -File "<DIR>\doctor.ps1" -Check Prerequisites
```

- Claude のアカウント 1 つにつき 10〜30 秒かかります。コマンドのタイムアウトは 10 分にします。
- `RESULT: OK` なら次へ進みます。`RESULT: NG (...)` なら、下の「点検項目と対処」の表に従います。
- `[SKIP] codex-cli` は問題ではありません(Codex を使っていないだけです)。

### 4. 登録して常駐を始める

```powershell
pwsh -NoProfile -File "<DIR>\install-startup.ps1" -Start
```

ログオン時の自動起動を登録し、その場で常駐を始めます。すでに常駐していれば入れ直します。常駐の開始を確かめてから戻るので、このコマンドが `RESULT: OK` で終わってから手順 5 に進みます。表示の指定を変えたいときは「指定できること」の表を見てください。

### 5. 導入後の状態を点検する

```powershell
pwsh -NoProfile -File "<DIR>\doctor.ps1" -Check Installation
```

- 最初の取得が終わるまで、最長 4 分待ちます(アカウントが 5 つ以上あるときは、1 つにつき 30 秒ずつ延びます)。コマンドのタイムアウトは 10 分にします。自分で `sleep` を挟む必要はありません。
- `RESULT: OK` なら導入は完了です。

### 6. ユーザーに報告する

あなたにはタスクトレイが見えません。次のことをユーザーに伝え、アイコンが見えるかを確かめてもらいます。

- タスクバー右端の通知領域に、アカウントごとのアイコンが出ていること。アカウントが 1 つなら使用率の数字、複数なら `CO` `CL` `CX` のような英字 2 文字と 2〜3 本のバーです(3 本目は Fable などモデル別の週間枠があるアカウントだけ)。
- 見当たらないときは、通知領域の `^`(隠れているインジケーター)の中にあること。そこからタスクバーへドラッグすると常に表示されます。`doctor.ps1` の `tray-visibility` が `WARN` なら、この説明を必ず伝えます。
- アイコンにマウスを載せると使用率とリセット時刻が出ること。右クリックで「今すぐ更新」と「終了」ができること。
- `doctor.ps1` の `claude-cache:<名前>` と `codex-cache` の行に出た内容。アカウントが複数あるときは、すべての行を伝えます。
  - `icon=` は、そのアカウントのアイコンに出る文字です(例: `icon=CO`)。どのアイコンがどのアカウントかを、この対応で伝えます。`icon=number` は、文字ではなく使用率の数字が出るという意味です。
  - `session` は 5時間枠、`week` は週間枠の使用率です(例: `session=13% week=41%`)。
- 置いた場所(`<DIR>`)。このフォルダを動かしたり消したりすると自動起動が壊れること。

## 指定できること

指定は `install-startup.ps1` に渡します。ショートカットに書き込まれ、以後の起動で毎回使われます。

- **今回渡さなかった項目は、前回の指定を引き継ぎます。** 変更したい項目だけを付けて、手順 4 のコマンドをもう一度実行します。例: `-PollMinutes 30 -NoCodex` で導入したあと `-Start -PollMinutes 15` を実行すると、間隔だけが 15 分になり、`-NoCodex` は残ります。
- **指定を取り消して既定に戻すときは `-Reset` を付けます。** `-Reset` は前回の指定をすべて捨てます。一部だけ残したいときは、`-Reset` と一緒に残したい指定を付け直します。例: Codex の表示を戻し、間隔 15 分は残す → `-Start -Reset -PollMinutes 15`。
- 実行すると、有効になった指定が `OPTIONS: ...` の行に出ます(何も無ければ `OPTIONS: (default)`)。意図どおりかをこの行で確かめます。

| 指定 | 既定 | 内容 |
|---|---|---|
| `-PollMinutes 15` | 10 | 取得の間隔(分)。5 以上 |
| `-NotifyThresholds 80,95` | 80,95 | 通知を出す使用率(%) |
| `-NoCodex` | なし | Codex を表示しない |
| `-ClaudeProfile "work=D:\claude\work,home=C:\Users\alice\.claude"` | 自動検出 | 表示する Claude のアカウントを `名前=設定ディレクトリ` で指定する。名前は英数字・`-`・`_`。全体を 1 組の二重引用符で囲み、複数あるときはカンマで区切る |

自動検出の内容(`-ClaudeProfile` を付けないとき):

1. `%USERPROFILE%\.claude-profiles\` の直下にあるフォルダのうち、中に `.credentials.json` というファイルがあるものを、それぞれ 1 アカウントとして表示します。フォルダ名がアカウントの名前になります。ファイルの有無だけを見て、中身は開きません。
2. 1 に当たるフォルダが 1 つも無ければ、既定の `%USERPROFILE%\.claude` を 1 アカウントとして表示します。
3. `%USERPROFILE%\.codex\auth.json` があれば、Codex も表示します(`-NoCodex` を付けたときを除く)。

ユーザーが `CLAUDE_CONFIG_DIR` を上記以外の場所で使い分けているときだけ、`-ClaudeProfile` が必要です。

### アカウントの名前とアイコンの文字

- **名前**は、自動検出ならフォルダ名、`-ClaudeProfile` なら `=` の左側に書いたものです。ツールチップの 1 行目に `[名前]` と出ます。アカウントが既定の 1 つだけのときは名前がありません。Codex の名前は常に `codex` です。
- **アイコンの文字**は、名前の先頭 2 文字を大文字にしたものです(`company` → `CO`)。Codex は常に `CX` です。名前が無いアカウントは、文字の代わりに使用率の数字が出ます。
- 先頭 2 文字が同じアカウントが複数あるときは、重なったものだけが「先頭 1 文字 + 連番」に変わります(`work`、`work2`、`workshop` → `W1`、`W2`、`W3`)。Codex の `CX` と重なったときは、Claude 側が変わります。
- アイコンの文字を自分で選びたいときは、`-ClaudeProfile` の名前を、先頭 2 文字が重ならないように付けます。名前に日本語などを使うと、アイコンの文字は小さすぎて読めません。英数字を勧めます。
- アカウントの数に決まった上限はありません。ただし、Claude のアカウント 1 つにつき、取得のたびに `claude` が 1 回起動します。`-ClaudeProfile` は、ショートカットの引数が 1023 文字に収まる範囲(パスの長さによります。目安は 12〜18 個)までです。超えると `install-startup.ps1` がエラーで止まります。自動検出にはこの制限がありません。
- Codex のアカウントは 1 つだけです(`%USERPROFILE%\.codex`)。

例(15 分間隔、Codex なし):

```powershell
pwsh -NoProfile -File "<DIR>\install-startup.ps1" -Start -PollMinutes 15 -NoCodex
```

`doctor.ps1 -Check Installation` は、導入時の指定をショートカットから読み取ります。同じ指定を付け直す必要はありません。導入前の `doctor.ps1 -Check Prerequisites` で指定を試したいときは、`-ClaudeProfile` と `-NoCodex` を同じ形で渡せます。

## 更新・入れ直し・削除

| したいこと | コマンド |
|---|---|
| 最新版にする | `git -C "<DIR>" pull` が終わってから `pwsh -NoProfile -File "<DIR>\install-startup.ps1" -Start` |
| 常駐を入れ直す | `pwsh -NoProfile -File "<DIR>\install-startup.ps1" -Start` |
| フォルダを移動したあと直す | 移動先を `<DIR>` として `pwsh -NoProfile -File "<DIR>\install-startup.ps1" -Start` |
| 状態を調べる | `pwsh -NoProfile -File "<DIR>\doctor.ps1"` |
| 削除する | `pwsh -NoProfile -File "<DIR>\install-startup.ps1" -Uninstall` で常駐の停止と登録の解除。そのあと、ユーザーの了承を得て `<DIR>` と `%LOCALAPPDATA%\ai-usage-tray` を消す |

- どの操作でも、前回の指定は自動で引き継がれます。付け直す必要はありません。
- `%LOCALAPPDATA%\ai-usage-tray` は、最後に取得できた使用率とリセット時刻をアカウントごとに保存するフォルダです(取得に失敗したときや再起動の直後に、前回の数字を表示するために使います)。認証情報は入っていません。常駐を止めたあとなら、いつ消しても構いません。

## 点検項目と対処

`doctor.ps1` は 1 項目を 1 行で `[状態] 項目名  詳細` の形で出します。`NG` が 1 つでもあると終了コードが 1 になります。`WARN` と `SKIP` は終了コードに影響しません。

| 項目 | NG / WARN のときの意味 | 対処 |
|---|---|---|
| `execution-policy` | 実行ポリシーがスクリプトの起動を止める | 詳細が `Zone.Identifier` なら `install-startup.ps1` を実行すれば解除される。`Restricted` / `AllSigned` なら組織の設定なので、ユーザーに伝えて止める |
| `claude-cli` | `claude` コマンドが見つからない | Claude Code が Windows に入っているかをユーザーに確かめる。入れるのはユーザーに頼む |
| `claude-usage:<名前>` | そのアカウントで使用率を取得できない | 詳細の先頭の語で分ける。`no-subscription-login`: そのアカウントはサブスクリプションでログインしていない。ユーザーにログインを頼む(API キーで使っているアカウントは使用率の枠が無いので対象外。そう伝える)。`timed-out`: 1 回だけやり直す。`config dir not found`: `-ClaudeProfile` のパスを直す。`unexpected-output` / `unreadable-output`: Claude Code の出力の形が変わった可能性がある。`claude --version` を添えてユーザーに伝える |
| `codex-cli` | `auth.json` はあるが `codex` コマンドが見つからない | Codex を使っていないなら `-NoCodex` を付けて導入する。使っているなら Codex CLI が Windows に入っているかをユーザーに確かめる |
| `codex-usage` | Codex の使用率を取得できない | 詳細の先頭の語で分ける。`timed-out` / `start-failed`: 1 回だけやり直す。`codex-error`: 続くメッセージが通信の失敗(`error sending request` など)なら 1 回だけやり直し、ログインに関するものならユーザーに `codex` へのログイン(ChatGPT アカウント)を頼む。Codex の表示が不要なら `-NoCodex` を付けて導入する |
| `options` | `-ClaudeProfile` の書き方が誤っている | 「指定できること」の表の形に直す |
| `startup` | 自動起動が未登録、または本体の場所が変わった(フォルダの移動・削除) | 手順 4 を実行する(今の `<DIR>` で登録し直される。前回の指定は引き継がれる)。`WARN`(`another copy`)は、別の場所にある本体が登録されているという意味。どちらを使うかをユーザーに確かめる |
| `process` | 常駐していない | 手順 4 を実行する。それでも `NG` なら `doctor.ps1`(指定なし)を実行し、`execution-policy` などの NG を先に直す |
| `claude-cache:<名前>` / `codex-cache` | 常駐が始まってから、そのアカウントの取得が 1 回も成功していない | `doctor.ps1 -Check Prerequisites` を実行し、同じ名前の `claude-usage:<名前>`(Codex なら `codex-usage`)の NG を直す |
| `tray-visibility` | (`WARN` のみ)アイコンが `^` の中に隠れているかもしれない | 手順 6 のとおりユーザーに伝える。あなたが設定を書き換える必要はない |

## 誤解しやすい挙動

- 二重に起動すると、後から起動した方は何も表示せずに終了します。エラーではありません。入れ直しは `install-startup.ps1 -Start` が古い方を止めてから行います。
- 取得は既定で 10 分おきです。数字がすぐ変わらないのは正常です。
- 取得のたびに `claude` が起動し、10〜30 秒ほど CPU を使います。常駐プロセスの下に一時的に `claude` や `node` のプロセスが現れるのは正常です。
- アイコンは Windows の上では `pwsh.exe` のものとして扱われます。設定アプリの「その他のシステム トレイ アイコン」の一覧に、ai-usage-tray という名前では出ません。
- サブスクリプションでログインしていないアカウントで `claude /usage` を実行すると、エラーにはならず `Total cost: $0.0000` という費用の表示が返ります。`doctor.ps1` はこれを `no-subscription-login` と判定します。
- スタートアップに登録したアプリは、ログオンから数分遅れて起動することがあります。

## このリポジトリを変更するとき

- テスト: `pwsh -NoProfile -Command "Invoke-Pester -Path '<DIR>\tests' -Output Detailed"`(Pester 5 が必要)。変更の前後で実行し、全件が通ることを確かめます。
- 変えてはいけない設計: このツールは公式の CLI を実行してその出力を読むだけにします。認証情報のファイルを開く処理、サービスの API を自分で呼ぶ処理、このツール自身の HTTP 通信は追加しません。理由は `docs/design.md` にあります。
- 起動オプションを増やしたら、`ConvertTo-TrayArgumentString` / `ConvertFrom-TrayArgumentString` / `Merge-TrayOptions`、`install-startup.ps1`、このファイルの「指定できること」の表、README をそろえて直します。
- `doctor.ps1` の項目を増やしたら、このファイルの「点検項目と対処」の表に行を足します。
