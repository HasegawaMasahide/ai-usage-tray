# 設計

## 目的

Claude Code と Codex CLI の使用率(5時間枠・週間枠)とリセット時刻を、CLI を開いていないときでも
タスクトレイで確認できるようにする。逼迫したら通知する。

## データ源の選び方

**方針: 公式の CLI を、利用者本人のログイン状態のまま実行し、その出力を読む。**
このツールが認証情報を読んだり、サービスの API を自分で呼んだりはしない。

| 案 | 採否 | 理由 |
|---|---|---|
| `claude -p /usage` を実行して出力を読む | 採用 | 公式の CLI をそのまま使うだけで、認証とトークン更新は Claude Code 本体が行う。`/usage` はローカルコマンドなのでモデルを呼ばず、使用量が増えない |
| Claude Code の OAuth トークンを読み、使用状況の API を直接呼ぶ | 却下 | Claude Code の文書は、サブスクリプションの OAuth 認証を Claude Code など Anthropic 純正のアプリでの利用に限っており、第三者が認証情報を収集することを認めていない |
| Claude Code の statusline に渡される情報を使う | 見送り | Claude Code のセッションが動いているときしか取れず、「開いていないときにも見たい」という目的に合わない |
| `codex app-server` の `account/rateLimits/read` | 採用 | Codex の app-server はクライアントを組み込むための公開インターフェースで、使用率を返すメソッドが用意されている |

## 取得の流れ

### Claude

1. プロファイルごとに `claude -p /usage --output-format json --no-session-persistence --strict-mcp-config` を起動する。
   `CLAUDE_CONFIG_DIR` にプロファイルの設定ディレクトリを渡す。既定の `~/.claude` のときは、トレイが継承した
   `CLAUDE_CONFIG_DIR` を外す。
   - `--no-session-persistence`: セッションの記録を残さない
   - `--strict-mcp-config`: MCP サーバーを起動しない(起動を軽くするため)
   - 標準入力は起動直後に閉じる(`-p` が入力の終端を待ち続けないように)
2. UI スレッドを塞がないよう、終了待ちは 500ms ごとの WinForms タイマーで行う。120 秒で打ち切る。
3. 出力 JSON の `result` から `Current session` / `Current week (...)` の行を正規表現で読む。
   - `Current session` → 5時間枠
   - `Current week (all models)` → 週間枠
   - それ以外の `Current week (<モデル名>)` → モデル別の週間枠(詳細メニューにだけ出す)
   - リセット時刻は `Sep 28, 4pm (Asia/Tokyo)` の形式。年が書かれていないので、2 日以上過去になるなら翌年とみなす。
     日付が無い場合は今日、過ぎていれば明日とみなす。
4. 使用率の行が 1 つも無ければ失敗とし、`result` の先頭行をエラー文として出す(未ログインなど)。

### Codex

`codex app-server --stdio` を起動し、`initialize` → `initialized` → `account/rateLimits/read` を送って終了する。
`primary` を 5時間枠、`secondary` を週間枠に対応させる。`clientInfo.name` には `ai-usage-tray` を名乗る。

## 表示と状態

- 取得の間隔は既定 10 分(下限 5 分)。claude の起動 1 回に CPU を 10〜30 秒使うため、短くしすぎない。
- 起動直後の初回取得はプロファイルごとに 20 秒ずつずらし、claude が同時に何本も動かないようにする。
- 取得に成功したら、使用率とリセット時刻を `%LOCALAPPDATA%\ai-usage-tray\<プロファイル>.json` に保存する。
  失敗時や再起動直後は、この前回値を `(HH:mm時点)` 付きで表示する。リセット時刻を過ぎた枠は古い%を出さない。
- 通知は閾値ごとに 1 回だけ出し、使用率が閾値を下回ったら再び通知できる状態に戻す。
- 二重起動は名前付きミューテックス(`Local\AiUsageTray`)で防ぐ。

## 既知の制約

- `/usage` の出力は人が読むためのテキストで、書式は予告なく変わりうる。変わったら取得失敗として扱い、
  前回値とエラー文を表示する。
- Windows 専用(WinForms の NotifyIcon を使う)。
