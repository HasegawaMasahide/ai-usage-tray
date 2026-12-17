# ai-usage-tray.ps1
# Claude Code / Codex CLI の使用率(5時間枠・週間枠)を Windows のタスクトレイに常駐表示する。
#
# データ源(Claude): 公式の Claude Code CLI を `claude -p /usage` で実行し、その出力を読む。
#   /usage はローカルコマンドなのでモデルは呼ばれず、使用量は増えない。
#   このツールは認証情報のファイルを開かず、トークンにも触れない。認証とトークン更新は
#   Claude Code 本体が行う。
# データ源(Codex): 公式の Codex CLI を `codex app-server --stdio` で起動し、
#   JSON-RPC の account/rateLimits/read を 1 回呼んで終了する。
#
# 複数プロファイル(%USERPROFILE%\.claude-profiles\<name>\ を CLAUDE_CONFIG_DIR として
# 使い分けている場合)は、プロファイルごとにアイコンを 1 つずつ表示する。
#
# このスクリプトは常駐するので、直接実行すると終了するまで戻らない。
# 常駐させるときは install-startup.ps1 -Start を使う。導入手順: AGENTS.md / 設計: docs/design.md
#Requires -Version 7.0
param(
    [int]$PollMinutes = 10,
    # 文字列で受ける: `pwsh -File ... -NotifyThresholds 80,95` では "80,95" という 1 個の文字列で届き、
    # [double[]] だと 8095 と解釈されてしまうため。ConvertTo-ThresholdList で数値にする
    [string[]]$NotifyThresholds = @('80', '95'),
    # '名前=設定ディレクトリ' の並び。省略時は %USERPROFILE%\.claude-profiles を自動検出する
    [string[]]$ClaudeProfile,
    [switch]$NoCodex,
    [switch]$LoadFunctionsOnly
)

# claude の起動 1 回に CPU を 10 秒以上使うので、間隔は 5 分より短くしない
$PollMinutes = [Math]::Max(5, $PollMinutes)

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
if (-not ('AiUsageTray.NativeMethods' -as [type])) {
    Add-Type -Namespace AiUsageTray -Name NativeMethods -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr handle);
'@
}

# --- 起動オプションの解釈 ----------------------------------------------------
# スタートアップのショートカットは `pwsh -File` で起動するので、配列の値は
# カンマ区切りの 1 個の文字列として届く。どちらの渡し方でも同じ結果になるよう、ここで分ける。

function ConvertTo-ThresholdList([string[]]$values) {
    $list = @()
    foreach ($v in @($values)) {
        foreach ($part in ("$v" -split '[,\s]+')) {
            if (-not $part) { continue }
            $n = 0.0
            if (-not [double]::TryParse($part, [System.Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture, [ref]$n)) {
                throw "NotifyThresholds は数値で指定してください: '$part'"
            }
            if ($n -le 0 -or $n -gt 100) { throw "NotifyThresholds は 0 より大きく 100 以下で指定してください: '$part'" }
            $list += $n
        }
    }
    @($list | Sort-Object -Unique)
}

function ConvertFrom-ClaudeProfileSpec([string[]]$specs, [string]$defaultConfigDir) {
    $result = @()
    foreach ($s in @($specs)) {
        foreach ($part in ("$s" -split ',')) {
            $part = $part.Trim()
            if (-not $part) { continue }
            $i = $part.IndexOf('=')
            if ($i -le 0 -or $i -eq $part.Length - 1) {
                throw "ClaudeProfile は '名前=設定ディレクトリ' の形で指定してください: '$part'"
            }
            $name = $part.Substring(0, $i).Trim()
            $path = $part.Substring($i + 1).Trim().Trim('"').TrimEnd('\', '/')
            # 名前はアイコンのラベルとキャッシュのファイル名に使う。codex / default は予約済み
            if ($name -notmatch '^[A-Za-z0-9_-]+$' -or $name -in @('codex', 'default')) {
                throw "ClaudeProfile の名前は英数字・ハイフン・アンダースコアで指定してください(codex と default は使えません): '$name'"
            }
            if (@($result | Where-Object Name -eq $name).Count -gt 0) { throw "ClaudeProfile の名前が重複しています: '$name'" }
            # 既定の ~/.claude に CLAUDE_CONFIG_DIR を明示すると .claude.json の置き場所が変わるため、既定扱いにする
            $isDefault = $defaultConfigDir -and
                ([System.IO.Path]::GetFullPath($path).TrimEnd('\', '/') -ieq [System.IO.Path]::GetFullPath($defaultConfigDir).TrimEnd('\', '/'))
            $result += [pscustomobject]@{ Name = $name; Provider = 'claude'; ConfigDir = if ($isDefault) { $null } else { $path } }
        }
    }
    $result
}

function ConvertTo-TrayArgumentString([int]$PollMinutes, [string[]]$NotifyThresholds, [string[]]$ClaudeProfile, [bool]$NoCodex) {
    # ショートカットに書き込む引数。指定されたものだけを、-File で正しく届く形にして並べる
    $parts = @()
    if ($PollMinutes -gt 0) { $parts += "-PollMinutes $PollMinutes" }
    if ($NotifyThresholds) {
        $parts += '-NotifyThresholds ' + ((ConvertTo-ThresholdList $NotifyThresholds | ForEach-Object { $_.ToString([cultureinfo]::InvariantCulture) }) -join ',')
    }
    if ($ClaudeProfile) {
        $specs = ConvertFrom-ClaudeProfileSpec $ClaudeProfile $null | ForEach-Object { '{0}={1}' -f $_.Name, $_.ConfigDir }
        $parts += '-ClaudeProfile "{0}"' -f ($specs -join ',')
    }
    if ($NoCodex) { $parts += '-NoCodex' }
    $parts -join ' '
}

function ConvertFrom-TrayArgumentString([string]$arguments) {
    # ショートカットの引数(ConvertTo-TrayArgumentString が書いた形)から、導入時の指定を読み戻す。
    # 指定されていない項目は null(NoCodex は false)で返す
    $file = [regex]::Match($arguments, '-File\s+"([^"]+)"')
    $poll = [regex]::Match($arguments, '-PollMinutes\s+(\d+)')
    $thresholds = [regex]::Match($arguments, '-NotifyThresholds\s+([\d.,]+)')
    $profiles = [regex]::Match($arguments, '-ClaudeProfile\s+"([^"]*)"')
    @{
        ScriptPath       = if ($file.Success) { $file.Groups[1].Value } else { $null }
        PollMinutes      = if ($poll.Success) { [int]$poll.Groups[1].Value } else { $null }
        NotifyThresholds = if ($thresholds.Success) { @($thresholds.Groups[1].Value) } else { $null }
        ClaudeProfile    = if ($profiles.Success) { @($profiles.Groups[1].Value) } else { $null }
        NoCodex          = [bool]($arguments -match '(^|\s)-NoCodex(\s|$)')
    }
}

function Merge-TrayOptions($previous, $given) {
    # 入れ直しや更新で指定が消えないよう、今回指定されなかった項目は前回の指定を引き継ぐ。
    # $previous が null(初回、または -Reset)なら、今回の指定だけを使う
    $merged = @{
        PollMinutes      = $given.PollMinutes
        NotifyThresholds = $given.NotifyThresholds
        ClaudeProfile    = $given.ClaudeProfile
        NoCodex          = [bool]$given.NoCodex
    }
    if ($null -ne $previous) {
        if (-not $merged.PollMinutes) { $merged.PollMinutes = $previous.PollMinutes }
        if (-not $merged.NotifyThresholds) { $merged.NotifyThresholds = $previous.NotifyThresholds }
        if (-not $merged.ClaudeProfile) { $merged.ClaudeProfile = $previous.ClaudeProfile }
        if (-not $merged.NoCodex) { $merged.NoCodex = [bool]$previous.NoCodex }
    }
    $merged
}

# --- 常駐の確認 (install-startup.ps1 と doctor.ps1 から使う) -------------------

function Get-TrayMutexName { 'Local\AiUsageTray' }

function Test-TrayRunning {
    # 起動方法によらず、常駐中ならこのミューテックスが存在する
    $m = $null
    if ([System.Threading.Mutex]::TryOpenExisting((Get-TrayMutexName), [ref]$m)) {
        $m.Dispose()
        return $true
    }
    $false
}

function Get-TrayProcess {
    # `pwsh -File ...\ai-usage-tray.ps1` で起動された常駐プロセス(このプロセス自身は除く)
    Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match '-File\s+"?[^"]*ai-usage-tray\.ps1' }
}

# --- 表示の判定 --------------------------------------------------------------

function Get-IconColor($percent) {
    if ($null -eq $percent) { return 'Gray' }
    if ($percent -gt 85) { return 'Red' }
    if ($percent -ge 60) { return 'Yellow' }
    return 'Green'
}

function Get-LevelDrawColor([string]$colorKey) {
    switch ($colorKey) {
        'Green'  { [System.Drawing.Color]::ForestGreen }
        'Yellow' { [System.Drawing.Color]::Gold }
        'Red'    { [System.Drawing.Color]::Crimson }
        default  { [System.Drawing.Color]::Gray }
    }
}

function Get-ModelWindows($model) {
    # モデル別の週間枠(Fable など)。Codex や、モデル別の枠が無いアカウントでは空
    if ($null -eq $model) { return @() }
    @(@($model.Others) | Where-Object { $null -ne $_ })
}

function Get-WindowShortLabel([string]$label) {
    # '週間 (Fable)' → 'Fable'。ツールチップは 127 文字までなので短い名前で出す
    $m = [regex]::Match($label, '^週間 \((?<name>.+)\)$')
    if ($m.Success) { return $m.Groups['name'].Value }
    $label
}

function Get-DisplayPercent($model) {
    # モデル別の週間枠も含め、いちばん逼迫している枠の使用率。Fable だけ上限に達していても見落とさない
    if ($null -eq $model) { return $null }
    $values = @($model.FiveHour, $model.SevenDay) + @(Get-ModelWindows $model) |
        Where-Object { $null -ne $_ -and $null -ne $_.Utilization } |
        ForEach-Object { $_.Utilization }
    if (@($values).Count -eq 0) { return $null }
    (@($values) | Measure-Object -Maximum).Maximum
}

function Get-EffectiveUtilization($window, [DateTimeOffset]$now) {
    if ($null -eq $window) { return $null }
    if ($null -ne $window.ResetsAt -and $window.ResetsAt -le $now) { return $null }
    $window.Utilization
}

function Get-ModelWeekPercent($model, [DateTimeOffset]$now) {
    # アイコンの 3 本目のバー: モデル別の週間枠のうち、いちばん逼迫しているもの
    $values = @(Get-ModelWindows $model | ForEach-Object { Get-EffectiveUtilization $_ $now } | Where-Object { $null -ne $_ })
    if ($values.Count -eq 0) { return $null }
    ($values | Measure-Object -Maximum).Maximum
}

function Format-ResetTime([DateTimeOffset]$resetsAt, [DateTimeOffset]$now) {
    $local = $resetsAt.ToLocalTime()
    if ($local.Date -eq $now.ToLocalTime().Date) { return $local.ToString('HH:mm') }
    return $local.ToString('M/d HH:mm')
}

# ツールチップは 1 枠 1 行にし、枠の名前の後ろをタブで区切って列を揃える。
# トレイのツールチップは Segoe UI(プロポーショナル)なので空白では揃わないが、タブは揃う(実機で確認)。
# 数字は等幅なので、桁の少ない%は figure space(U+2007、数字 1 文字と同じ幅)で右に寄せる。
#   5時間	  6% → 23:00
#   週間	 63% → 12/21 05:00
#   Fable	100% → 12/21 05:00

function Format-TooltipPercent($utilization) {
    $digits = [string][Math]::Round($utilization)
    ([string][char]0x2007) * [Math]::Max(0, 3 - $digits.Length) + $digits + '%'
}

function Get-TooltipText($model, [DateTimeOffset]$now, $staleSince) {
    $defs = @(
        @{ Label = '5時間'; Window = $model.FiveHour },
        @{ Label = '週間'; Window = $model.SevenDay }
    )
    foreach ($o in Get-ModelWindows $model) { $defs += @{ Label = (Get-WindowShortLabel $o.Label); Window = $o } }
    $lines = foreach ($def in $defs) {
        $w = $def.Window
        $value = if ($null -eq $w -or $null -eq $w.Utilization) {
            '?'
        } elseif ($null -eq $w.ResetsAt) {
            Format-TooltipPercent $w.Utilization
        } elseif ($null -ne $staleSince -and $w.ResetsAt -le $now) {
            # 前回値のリセット時刻を過ぎている: 古い%を出すと誤解を招くので出さない
            'リセット済'
        } else {
            '{0} → {1}' -f (Format-TooltipPercent $w.Utilization), (Format-ResetTime $w.ResetsAt $now)
        }
        "{0}`t{1}" -f $def.Label, $value
    }
    $text = $lines -join "`n"
    if ($null -ne $staleSince) {
        $text += "`n({0}時点)" -f ([DateTimeOffset]$staleSince).ToLocalTime().ToString('HH:mm')
    }
    if ($text.Length -gt 127) { $text = $text.Substring(0, 127) }
    $text
}

function Get-TooltipBody($state, [DateTimeOffset]$now) {
    $staleSince = if ($state.IsStale -and $null -ne $state.LastSuccess) { $state.LastSuccess } else { $null }
    if ($null -eq $state.Model) {
        if ($null -ne $state.ErrorText) { return $state.ErrorText }
        return Get-TooltipText $null $now $staleSince
    }
    # 取得に失敗しても前回値(再起動をまたいだキャッシュを含む)は消さずに見せる
    $text = Get-TooltipText $state.Model $now $staleSince
    if ($null -ne $state.ErrorText) { $text += "`n※" + $state.ErrorText }
    $text
}

function Get-TooltipPrefix([string]$name) {
    # アカウント名は 1 行目に単独で出す
    if ([string]::IsNullOrEmpty($name)) { return '' }
    "[{0}]`n" -f $name
}

function Format-DetailLine([string]$label, $window, [DateTimeOffset]$now) {
    if ($null -eq $window -or $null -eq $window.Utilization) { return "{0}: —" -f $label }
    $reset = if ($null -eq $window.ResetsAt) { '' }
             elseif ($window.ResetsAt -le $now) { '（リセット済）' }
             else { '（リセット {0}）' -f (Format-ResetTime $window.ResetsAt $now) }
    '{0}: {1}%{2}' -f $label, [Math]::Round($window.Utilization), $reset
}

function Get-DetailLines($model, [DateTimeOffset]$now) {
    $lines = @(
        Format-DetailLine '5時間枠' $model.FiveHour $now
        Format-DetailLine '週間枠' $model.SevenDay $now
    )
    foreach ($o in @($model.Others)) {
        if ($null -ne $o) { $lines += Format-DetailLine $o.Label $o $now }
    }
    $lines
}

function Get-ThresholdNotifications($model, [hashtable]$notified, [double[]]$thresholds, [string]$providerLabel = 'Claude') {
    $messages = @()
    $state = @{}
    $defs = @(
        @{ Key = 'five_hour'; Label = '5時間枠'; Window = $model.FiveHour },
        @{ Key = 'seven_day'; Label = '週間枠'; Window = $model.SevenDay }
    )
    foreach ($o in Get-ModelWindows $model) { $defs += @{ Key = ('model:{0}' -f $o.Label); Label = $o.Label; Window = $o } }
    foreach ($def in $defs) {
        $w = $def.Window
        if ($null -eq $w -or $null -eq $w.Utilization) { continue }
        foreach ($th in $thresholds) {
            if ($w.Utilization -lt $th) { continue }  # 閾値未満: キーを立てない = 再武装
            $key = '{0}:{1}' -f $def.Key, $th
            if (-not $notified[$key]) {
                $messages += '{0} {1}が {2}% を超えました（現在 {3}%）' -f $providerLabel, $def.Label, $th, [Math]::Round($w.Utilization)
            }
            $state[$key] = $true
        }
    }
    @{ Messages = $messages; State = $state }
}

# --- Claude: `claude -p /usage` の出力を読む ---------------------------------
# 出力例(人が読むためのテキストなので、書式が変わると読めなくなる):
#   Current session: 13% used · resets Sep 25, 10:30pm (Asia/Tokyo)
#   Current week (all models): 41% used · resets Sep 28, 4pm (Asia/Tokyo)
#   Current week (Fable): 15% used · resets Sep 28, 4pm (Asia/Tokyo)
#   Current session: 0% used          ← 枠が始まっていないとリセット時刻は出ない
# 2026-12 時点では、使用率とリセット時刻の間に経過の項目が挟まる:
#   Current session: 3% used · 16m of 5h · resets Dec 17, 1:20am (Asia/Tokyo)
#   Current week (all models): 21% used · day 3 of 7 · resets Dec 21, 5am (Asia/Tokyo)
# 挟まる項目は今後も増減しうるので、"used" より後ろは "resets ..." だけを探して読む。

function New-ZonedTime($tz, [int]$year, [int]$month, [int]$day, [int]$hour, [int]$minute) {
    $dt = [datetime]::new($year, $month, $day, $hour, $minute, 0, [DateTimeKind]::Unspecified)
    [DateTimeOffset]::new($dt, $tz.GetUtcOffset($dt))
}

function ConvertFrom-UsageResetText([string]$text, [DateTimeOffset]$now) {
    # 例: "Sep 28, 4pm (Asia/Tokyo)" / "Sep 25, 10:30pm (Asia/Tokyo)" / "10:30pm (Asia/Tokyo)"
    $pattern = '^(?:(?<mon>[A-Za-z]{3})[A-Za-z]*\.?\s+(?<day>\d{1,2}),?\s+)?(?<h>\d{1,2})(?::(?<min>\d{2}))?\s*(?<ampm>am|pm)(?:\s*\((?<tz>[^)]+)\))?$'
    $m = [regex]::Match($text.Trim(), $pattern, 'IgnoreCase')
    if (-not $m.Success) { return $null }
    try {
        $tz = [TimeZoneInfo]::Local
        if ($m.Groups['tz'].Success) {
            try { $tz = [TimeZoneInfo]::FindSystemTimeZoneById($m.Groups['tz'].Value) } catch { $tz = [TimeZoneInfo]::Local }
        }
        $hour = [int]$m.Groups['h'].Value % 12
        if ($m.Groups['ampm'].Value -ieq 'pm') { $hour += 12 }
        $minute = if ($m.Groups['min'].Success) { [int]$m.Groups['min'].Value } else { 0 }
        $nowInTz = [TimeZoneInfo]::ConvertTime($now, $tz)
        if ($m.Groups['mon'].Success) {
            $months = @('jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec')
            $month = [array]::IndexOf($months, $m.Groups['mon'].Value.Substring(0, 3).ToLowerInvariant()) + 1
            if ($month -le 0) { return $null }
            $day = [int]$m.Groups['day'].Value
            $candidate = New-ZonedTime $tz $nowInTz.Year $month $day $hour $minute
            # 年が書かれていないので、大きく過去になるなら翌年とみなす(12月→1月の年またぎ)
            if ($candidate -lt $now.AddDays(-2)) {
                $candidate = New-ZonedTime $tz ($nowInTz.Year + 1) $month $day $hour $minute
            }
        } else {
            $candidate = New-ZonedTime $tz $nowInTz.Year $nowInTz.Month $nowInTz.Day $hour $minute
            if ($candidate -lt $now) { $candidate = $candidate.AddDays(1) }
        }
        $candidate
    } catch { $null }
}

function ConvertFrom-ClaudeUsageText([string]$text, [DateTimeOffset]$now) {
    $pattern = '^Current (?<kind>session|week)(?:\s*\((?<scope>[^)]+)\))?\s*:\s*(?<pct>\d+(?:\.\d+)?)%\s*used(?<rest>.*)$'
    $resetPattern = '[·•|-]\s*resets\s+(?<reset>.+)$'
    $fiveHour = $null
    $sevenDay = $null
    $others = @()
    foreach ($line in ($text -split "`r?`n")) {
        $m = [regex]::Match($line.Trim(), $pattern, 'IgnoreCase')
        if (-not $m.Success) { continue }
        $pct = [double]::Parse($m.Groups['pct'].Value, [cultureinfo]::InvariantCulture)
        $rm = [regex]::Match($m.Groups['rest'].Value, $resetPattern, 'IgnoreCase')
        $resets = if ($rm.Success) { ConvertFrom-UsageResetText $rm.Groups['reset'].Value $now } else { $null }
        if ($m.Groups['kind'].Value -ieq 'session') {
            if ($null -eq $fiveHour) { $fiveHour = [pscustomobject]@{ Utilization = $pct; ResetsAt = $resets } }
        } elseif (-not $m.Groups['scope'].Success -or $m.Groups['scope'].Value -ieq 'all models') {
            if ($null -eq $sevenDay) { $sevenDay = [pscustomobject]@{ Utilization = $pct; ResetsAt = $resets } }
        } else {
            $others += [pscustomobject]@{ Label = ('週間 ({0})' -f $m.Groups['scope'].Value); Utilization = $pct; ResetsAt = $resets }
        }
    }
    if ($null -eq $fiveHour -and $null -eq $sevenDay -and $others.Count -eq 0) { return $null }
    [pscustomobject]@{ FiveHour = $fiveHour; SevenDay = $sevenDay; Others = @($others) }
}

function ConvertFrom-ClaudeUsageOutput([string]$stdout, [DateTimeOffset]$now) {
    # --output-format json は 1 行の JSON。念のため最後の { で始まる行を使う
    $jsonLine = @(($stdout -split "`r?`n") | Where-Object { $_.TrimStart().StartsWith('{') }) | Select-Object -Last 1
    $obj = $null
    if ($jsonLine) { try { $obj = $jsonLine | ConvertFrom-Json -ErrorAction Stop } catch { $obj = $null } }
    if ($null -eq $obj -or $null -eq $obj.result) {
        return @{ Ok = $false; ErrorCode = 'unreadable-output'; ErrorText = 'claude /usage の出力を解釈できません' }
    }
    $model = if (-not $obj.is_error) { ConvertFrom-ClaudeUsageText ([string]$obj.result) $now } else { $null }
    if ($null -eq $model) {
        $first = @(([string]$obj.result) -split "`r?`n" | Where-Object { $_.Trim() }) | Select-Object -First 1
        # サブスクリプションでログインしていない(未ログイン、または API キーで利用中)と、
        # /usage は使用率の代わりに "Total cost: $0.0000 ..." という費用の表示を返す
        if (-not $obj.is_error -and "$first" -match '^\s*Total cost') {
            return @{ Ok = $false; ErrorCode = 'no-subscription-login'; ErrorText = 'サブスクリプションで未ログイン(claude で /login)' }
        }
        if ($first -and $first.Length -gt 60) { $first = $first.Substring(0, 60) + '…' }
        return @{ Ok = $false; ErrorCode = 'unexpected-output'; ErrorText = ('使用率を取得できません: {0}' -f $first) }
    }
    @{ Ok = $true; Model = $model }
}

function New-ClaudeUsageStartInfo([string]$claudeExe, [string]$configDir, [string]$workingDirectory) {
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $claudeExe
    # セッション記録を残さず、MCP サーバーも起動しない(起動を軽くするため)
    foreach ($arg in @('-p', '/usage', '--output-format', 'json', '--no-session-persistence', '--strict-mcp-config')) {
        $psi.ArgumentList.Add($arg)
    }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    # stdin を開いたままにすると -p が標準入力の終端を待ち続けることがあるので、起動直後に閉じる
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.WorkingDirectory = $workingDirectory
    if ($configDir) {
        $psi.Environment['CLAUDE_CONFIG_DIR'] = $configDir
    } else {
        # 既定の ~/.claude を使う。トレイ自身が継承した CLAUDE_CONFIG_DIR は外す
        [void]$psi.Environment.Remove('CLAUDE_CONFIG_DIR')
    }
    $psi
}

# --- CLI の場所を探す --------------------------------------------------------

function Select-CliCandidate([string[]]$paths) {
    # npm が置く拡張子なしのシム(sh 用)は Windows では起動できないので除く。.exe を優先する
    foreach ($ext in '.exe', '.cmd', '.bat') {
        $hit = @($paths) | Where-Object { $_ -and [System.IO.Path]::GetExtension($_) -ieq $ext } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    $null
}

function Initialize-FnmEnvironment {
    # fnm で管理している Node.js に入れた CLI は、-NoProfile で起動すると PATH に無い。
    # fnm があれば、このプロセスの中だけ環境を整える(1 回だけ)
    if ($script:FnmInitialized) { return }
    $script:FnmInitialized = $true
    try {
        if (-not (Get-Command fnm -CommandType Application -ErrorAction SilentlyContinue)) { return }
        $fnmEnv = & fnm env --shell powershell 2>$null
        if ($fnmEnv) {
            $fnmEnv | Out-String -Stream | ForEach-Object {
                try { Invoke-Expression $_ } catch {}
            }
        }
    } catch {}
}

function Resolve-CliCommand([string]$name) {
    if ($null -eq $script:CliPathCache) { $script:CliPathCache = @{} }
    $cached = $script:CliPathCache[$name]
    if ($cached) {
        if (Test-Path -LiteralPath $cached) { return $cached }
        $script:FnmInitialized = $false  # 覚えていた場所が消えた: 探し直す
    }
    $find = {
        Select-CliCandidate @(Get-Command $name -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object Source)
    }
    $path = & $find
    if (-not $path) {
        Initialize-FnmEnvironment
        $path = & $find
    }
    if (-not $path -and $name -eq 'claude') {
        $fallback = Join-Path $env:USERPROFILE '.local\bin\claude.exe'
        if (Test-Path -LiteralPath $fallback) { $path = $fallback }
    }
    if ($path) { $script:CliPathCache[$name] = $path }
    $path
}

function Resolve-ClaudeExecutable { Resolve-CliCommand 'claude' }

function Get-DefaultClaudeProfiles([string]$ProfilesRoot) {
    # プロファイルの判定はファイルの有無だけで行い、中身は開かない
    $found = @()
    if (Test-Path -LiteralPath $ProfilesRoot) {
        Get-ChildItem -LiteralPath $ProfilesRoot -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name |
            ForEach-Object {
                if (Test-Path -LiteralPath (Join-Path $_.FullName '.credentials.json')) {
                    $found += [pscustomobject]@{ Name = $_.Name; Provider = 'claude'; ConfigDir = $_.FullName }
                }
            }
    }
    if (@($found).Count -gt 0) { return $found }
    @([pscustomobject]@{ Name = $null; Provider = 'claude'; ConfigDir = $null })
}

# --- Codex: `codex app-server` の account/rateLimits/read --------------------

function Get-CodexProfile([string]$CodexHome) {
    # ログイン状態の判定は app-server に任せる。ここでは auth.json の有無だけを見る
    if (-not (Test-Path -LiteralPath (Join-Path $CodexHome 'auth.json'))) { return @() }
    @([pscustomobject]@{ Name = 'codex'; Provider = 'codex'; ConfigDir = $null })
}

function Get-TrayProfiles([string[]]$ClaudeProfile, [bool]$NoCodex, [string]$UserProfileDir) {
    # トレイに表示するアカウントの一覧。doctor.ps1 も同じ関数で同じ一覧を得る
    $claude = if ($ClaudeProfile) {
        ConvertFrom-ClaudeProfileSpec $ClaudeProfile (Join-Path $UserProfileDir '.claude')
    } else {
        Get-DefaultClaudeProfiles -ProfilesRoot (Join-Path $UserProfileDir '.claude-profiles')
    }
    $codex = if ($NoCodex) { @() } else { Get-CodexProfile -CodexHome (Join-Path $UserProfileDir '.codex') }
    $all = @($claude) + @($codex)
    $labels = @(Get-UniqueProfileLabels $all)
    for ($i = 0; $i -lt $all.Count; $i++) {
        $all[$i] | Add-Member -NotePropertyName Label -NotePropertyValue $labels[$i] -Force
    }
    $all
}

function Send-CodexRpc($stdin, [string]$json) {
    $stdin.Write($json)
    $stdin.Write("`n")
    $stdin.Flush()
}

function Wait-CodexRpcResponse($stdout, [int]$id, [int]$timeoutMs) {
    $deadline = [DateTime]::UtcNow.AddMilliseconds($timeoutMs)
    while ($true) {
        $remain = [int]([Math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds))
        if ($remain -le 0) { return $null }
        $task = $stdout.ReadLineAsync()
        if (-not $task.Wait($remain)) { return $null }
        $line = $task.Result
        if ($null -eq $line) { return $null }
        try { $obj = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
        if ($obj.PSObject.Properties.Name -contains 'id' -and "$($obj.id)" -eq "$id") { return $obj }
    }
}

function Invoke-CodexRateLimitsRpc {
    $exe = Resolve-CliCommand 'codex'
    if (-not $exe) { return @{ Ok = $false; ErrorCode = 'not-found'; ErrorText = 'codex コマンドが見つかりません' } }

    # npm で入れた codex は .cmd のシムになる。.cmd も .exe と同じように起動できる
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $exe
    $psi.ArgumentList.Add('app-server')
    $psi.ArgumentList.Add('--stdio')
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
    } catch {
        return @{ Ok = $false; ErrorCode = 'start-failed'; ErrorText = 'codex app-server の起動に失敗しました' }
    }

    try {
        [void]$proc.StandardError.ReadToEndAsync()
        $initReq = @{
            id     = 1
            method = 'initialize'
            params = @{ clientInfo = @{ name = 'ai-usage-tray'; version = '0.1.0' } }
        } | ConvertTo-Json -Compress -Depth 10
        Send-CodexRpc $proc.StandardInput $initReq
        $initResp = Wait-CodexRpcResponse $proc.StandardOutput 1 8000
        if ($null -eq $initResp) { return @{ Ok = $false; ErrorCode = 'timed-out'; ErrorText = 'codex app-server の初期化がタイムアウトしました' } }
        Send-CodexRpc $proc.StandardInput (@{ method = 'initialized' } | ConvertTo-Json -Compress)

        $rlReq = @{ id = 2; method = 'account/rateLimits/read' } | ConvertTo-Json -Compress
        Send-CodexRpc $proc.StandardInput $rlReq
        $rlResp = Wait-CodexRpcResponse $proc.StandardOutput 2 8000
        if ($null -eq $rlResp) { return @{ Ok = $false; ErrorCode = 'timed-out'; ErrorText = 'account/rateLimits/read がタイムアウトしました' } }
        if ($rlResp.PSObject.Properties.Name -contains 'error') {
            # 未ログインや通信の失敗は、Codex がここでエラーとして返す
            return @{ Ok = $false; ErrorCode = 'codex-error'; ErrorDetail = "$($rlResp.error.message)"; ErrorText = ('codex エラー: {0}' -f $rlResp.error.message) }
        }
        @{ Ok = $true; Data = $rlResp.result }
    } finally {
        # .cmd 経由だと cmd.exe の下に本体がぶら下がるので、子プロセスごと終了させる
        try { if (-not $proc.HasExited) { $proc.Kill($true) } } catch {}
        $proc.Dispose()
    }
}

function ConvertTo-CodexUsageWindow($raw) {
    if ($null -eq $raw) { return $null }
    $resets = $null
    if ($null -ne $raw.resetsAt) {
        try { $resets = [DateTimeOffset]::FromUnixTimeSeconds([int64]$raw.resetsAt) } catch { $resets = $null }
    }
    [pscustomobject]@{ Utilization = [double]$raw.usedPercent; ResetsAt = $resets }
}

function ConvertTo-UsageModelFromCodex($raw) {
    $rl = $raw.rateLimits
    [pscustomobject]@{
        FiveHour = ConvertTo-CodexUsageWindow $rl.primary
        SevenDay = ConvertTo-CodexUsageWindow $rl.secondary
        Others   = @()
    }
}

function Invoke-CodexUsageFetch {
    $rl = Invoke-CodexRateLimitsRpc
    if (-not $rl.Ok) { return @{ Ok = $false; ErrorCode = $rl.ErrorCode; ErrorDetail = $rl.ErrorDetail; ErrorText = $rl.ErrorText } }
    @{ Ok = $true; Model = (ConvertTo-UsageModelFromCodex $rl.Data) }
}

# --- 前回値キャッシュ -------------------------------------------------------
# 取得に失敗したときや再起動直後でも最後に取れた数字を出せるよう、成功時のモデルを
# %LOCALAPPDATA%\ai-usage-tray\ に保存する。中身は使用率とリセット時刻だけ。
# ファイル名は Claude が claude-<名前>.json(名前なしは claude-default.json)、Codex が codex.json。
# 種類を付けるのは、"codex" という名前の Claude アカウントが Codex のファイルを上書きしないようにするため

function Get-UsageCachePath([string]$cacheRoot, [string]$name, [string]$provider = 'claude') {
    if ($provider -eq 'codex') { return Join-Path $cacheRoot 'codex.json' }
    $fileName = if ([string]::IsNullOrEmpty($name)) { 'default' } else { $name }
    Join-Path $cacheRoot ('claude-{0}.json' -f $fileName)
}

function ConvertTo-CacheWindow($w) {
    if ($null -eq $w) { return $null }
    # 日時は epoch ミリ秒で持つ(ConvertFrom-Json の日付自動変換に振り回されないため)
    [ordered]@{
        Label          = $w.Label
        Utilization    = $w.Utilization
        ResetsAtUnixMs = if ($null -ne $w.ResetsAt) { ([DateTimeOffset]$w.ResetsAt).ToUnixTimeMilliseconds() } else { $null }
    }
}

function ConvertFrom-CacheWindow($raw, [bool]$withLabel) {
    if ($null -eq $raw) { return $null }
    $w = [ordered]@{}
    if ($withLabel) { $w.Label = [string]$raw.Label }
    $w.Utilization = if ($null -ne $raw.Utilization) { [double]$raw.Utilization } else { $null }
    $w.ResetsAt = if ($null -ne $raw.ResetsAtUnixMs) { [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$raw.ResetsAtUnixMs) } else { $null }
    [pscustomobject]$w
}

function ConvertTo-UsageCacheJson($model, [DateTimeOffset]$savedAt) {
    [ordered]@{
        SavedAtUnixMs = $savedAt.ToUnixTimeMilliseconds()
        Model         = [ordered]@{
            FiveHour = ConvertTo-CacheWindow $model.FiveHour
            SevenDay = ConvertTo-CacheWindow $model.SevenDay
            Others   = @(@($model.Others) | Where-Object { $null -ne $_ } | ForEach-Object { ConvertTo-CacheWindow $_ })
        }
    } | ConvertTo-Json -Depth 6
}

function ConvertFrom-UsageCacheJson([string]$json) {
    if ([string]::IsNullOrWhiteSpace($json)) { return $null }
    try {
        $obj = $json | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $obj.Model -or $null -eq $obj.SavedAtUnixMs) { return $null }
        @{
            Model   = [pscustomobject]@{
                FiveHour = ConvertFrom-CacheWindow $obj.Model.FiveHour $false
                SevenDay = ConvertFrom-CacheWindow $obj.Model.SevenDay $false
                Others   = @(@($obj.Model.Others) | Where-Object { $null -ne $_ } | ForEach-Object { ConvertFrom-CacheWindow $_ $true })
            }
            SavedAt = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$obj.SavedAtUnixMs)
        }
    } catch { $null }
}

function Save-UsageCache([string]$path, $model, [DateTimeOffset]$savedAt) {
    try {
        $dir = Split-Path -Parent $path
        if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
        $tmp = "$path.tmp"
        Set-Content -LiteralPath $tmp -Value (ConvertTo-UsageCacheJson $model $savedAt) -Encoding utf8
        Move-Item -LiteralPath $tmp -Destination $path -Force
    } catch {}  # キャッシュは補助機能なので、書けなくても表示は続ける
}

function Read-UsageCache([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try { ConvertFrom-UsageCacheJson (Get-Content -LiteralPath $path -Raw) } catch { $null }
}

# --- アイコン ---------------------------------------------------------------

function Add-UsageBarSegment($g, [float]$y, $percent, [bool]$stale) {
    $trackBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(90, 90, 90))
    try { $g.FillRectangle($trackBrush, 2, $y, 12, 2) } finally { $trackBrush.Dispose() }
    if ($null -ne $percent) {
        $fillWidth = [Math]::Max(1.0, 12.0 * ([Math]::Min(100, $percent) / 100.0))
        # stale(前回値)は長さだけ残してグレーにし、最新値と見分けられるようにする
        $fillColor = if ($stale) { [System.Drawing.Color]::Silver } else { Get-LevelDrawColor (Get-IconColor $percent) }
        $fillBrush = [System.Drawing.SolidBrush]::new($fillColor)
        try { $g.FillRectangle($fillBrush, 2, $y, [float]$fillWidth, 2) } finally { $fillBrush.Dispose() }
    }
}

function New-UsageIcon($percent, [bool]$stale = $false, [string]$label = $null, $fiveHourPercent = $null, $sevenDayPercent = $null, $modelWeekPercent = $null, [bool]$showModelBar = $false) {
    $colorKey = if ($stale) { 'Gray' } else { Get-IconColor $percent }
    $levelColor = Get-LevelDrawColor $colorKey

    $bmp = [System.Drawing.Bitmap]::new(16, 16)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $fmt = [System.Drawing.StringFormat]::new()
        $fmt.Alignment = [System.Drawing.StringAlignment]::Center
        $fmt.LineAlignment = [System.Drawing.StringAlignment]::Center
        try {
            if ($label) {
                # 複数プロファイル時: どのアカウントか分かる英字ラベル(CO/CL/CX 等)と、
                # 上から 5時間枠・週間枠・モデル別の週間枠(Fable など。あるアカウントだけ)のバーを描く。
                # 正確な%はツールチップで見る
                $backBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(55, 55, 55))
                try { $g.FillEllipse($backBrush, 0, 0, 15, 15) } finally { $backBrush.Dispose() }

                # バーが 3 本のときは、ラベルを 1px 上げて場所を空ける
                $labelTop = if ($showModelBar) { -6 } else { -5 }
                $font = [System.Drawing.Font]::new('Segoe UI', 5.5, [System.Drawing.FontStyle]::Bold)
                try {
                    $g.DrawString($label, $font, [System.Drawing.Brushes]::White, [System.Drawing.RectangleF]::new(0, $labelTop, 16, 16), $fmt)
                } finally { $font.Dispose() }

                if ($showModelBar) {
                    Add-UsageBarSegment $g 7.5 $fiveHourPercent $stale
                    Add-UsageBarSegment $g 10.5 $sevenDayPercent $stale
                    Add-UsageBarSegment $g 13.5 $modelWeekPercent $stale
                } else {
                    Add-UsageBarSegment $g 9.5 $fiveHourPercent $stale
                    Add-UsageBarSegment $g 12.5 $sevenDayPercent $stale
                }
            } else {
                # 単一プロファイル: 背景色で逼迫度、中央に%数字
                $text = if ($null -eq $percent) { '?' }
                        elseif ($percent -ge 100) { '!' }
                        else { [string][int][Math]::Round($percent) }
                $textBrush = if ($colorKey -eq 'Yellow') { [System.Drawing.Brushes]::Black } else { [System.Drawing.Brushes]::White }

                $backBrush = [System.Drawing.SolidBrush]::new($levelColor)
                try { $g.FillEllipse($backBrush, 0, 0, 15, 15) } finally { $backBrush.Dispose() }

                $font = [System.Drawing.Font]::new('Segoe UI', 7, [System.Drawing.FontStyle]::Bold)
                try {
                    $g.DrawString($text, $font, $textBrush, [System.Drawing.RectangleF]::new(0, 0, 16, 16), $fmt)
                } finally { $font.Dispose() }
            }
        } finally { $fmt.Dispose() }
    } finally { $g.Dispose() }

    $hIcon = $bmp.GetHicon()
    [pscustomobject]@{
        Icon   = [System.Drawing.Icon]::FromHandle($hIcon)
        Handle = $hIcon
        Bitmap = $bmp
    }
}

function Remove-UsageIcon($bundle) {
    if ($null -eq $bundle) { return }
    $bundle.Icon.Dispose()
    [void][AiUsageTray.NativeMethods]::DestroyIcon($bundle.Handle)
    $bundle.Bitmap.Dispose()
}

function Get-ProfileLabel([string]$name, [string]$provider) {
    # 頭文字だけだと company/client/codex が全部 "C" で衝突するため、Codex は固定ラベル、
    # それ以外は名前の先頭 2 文字を使う。小文字は 16px で l/i, o/0 が紛らわしいので大文字にする
    if ([string]::IsNullOrEmpty($name)) { return $null }
    if ($provider -eq 'codex') { return 'CX' }
    if ($name.Length -ge 2) { return $name.Substring(0, 2).ToUpper() }
    $name.ToUpper()
}

function Get-UniqueProfileLabels($profiles) {
    # 先頭 2 文字が同じアカウント(work / work2 など)は、アイコンで見分けがつかない。
    # 重なったものだけを「先頭 1 文字 + 連番」(W1, W2 ...)に変える。Codex の CX は固定で、変えるのは Claude 側
    $profiles = @($profiles)
    $base = @($profiles | ForEach-Object { Get-ProfileLabel $_.Name $_.Provider })
    $counts = @{}
    foreach ($b in $base) { if ($b) { $counts[$b] = 1 + [int]$counts[$b] } }
    $keeps = { param($i) -not $base[$i] -or $counts[$base[$i]] -eq 1 -or $profiles[$i].Provider -eq 'codex' }

    $used = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    for ($i = 0; $i -lt $base.Count; $i++) {
        if ($base[$i] -and (& $keeps $i)) { [void]$used.Add($base[$i]) }
    }
    $labels = @($base)
    for ($i = 0; $i -lt $base.Count; $i++) {
        if (& $keeps $i) { continue }
        $letter = $base[$i].Substring(0, 1)
        foreach ($suffix in '123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'.ToCharArray()) {
            if ($used.Add("$letter$suffix")) { $labels[$i] = "$letter$suffix"; break }
        }
    }
    $labels
}

# --- 状態の更新と UI --------------------------------------------------------

function New-ProfileContext($profileDef) {
    $provider = if ($profileDef.PSObject.Properties.Name -contains 'Provider' -and $profileDef.Provider) {
        $profileDef.Provider
    } else {
        'claude'
    }
    $configDir = if ($profileDef.PSObject.Properties.Name -contains 'ConfigDir') { $profileDef.ConfigDir } else { $null }
    # Get-TrayProfiles が重複を避けたラベルを付けていれば、それを使う
    $label = if ($profileDef.PSObject.Properties.Name -contains 'Label') { $profileDef.Label } else { Get-ProfileLabel $profileDef.Name $provider }
    [pscustomobject]@{
        Name        = $profileDef.Name
        Provider    = $provider
        Label       = $label
        ConfigDir   = $configDir
        CachePath   = $null
        State       = @{
            Model       = $null
            LastSuccess = $null
            IsStale     = $true
            ErrorText   = $null
            Notified    = @{}
            Fetching    = $false
        }
        NotifyIcon  = $null
        IconBundle  = $null
        DetailItems = @()
        Timer       = $null
    }
}

function Update-UsageState($state, $result, [DateTimeOffset]$now) {
    # 取得結果を状態に反映する(UI には触らない)。失敗時は前回値を残す
    if (-not $result.Ok) {
        $state.IsStale = $true
        $state.ErrorText = $result.ErrorText
        return $false
    }
    $state.IsStale = $false
    $state.ErrorText = $null
    $state.Model = $result.Model
    $state.LastSuccess = $now
    $true
}

function Update-TrayUi($ctx) {
    $now = [DateTimeOffset]::UtcNow
    $state = $ctx.State

    # アイコン差し替え(旧ハンドルは破棄)。リセット時刻を過ぎた前回値はバーに出さない
    $fiveHourPct = if ($null -ne $state.Model) { Get-EffectiveUtilization $state.Model.FiveHour $now } else { $null }
    $sevenDayPct = if ($null -ne $state.Model) { Get-EffectiveUtilization $state.Model.SevenDay $now } else { $null }
    $modelPct = Get-ModelWeekPercent $state.Model $now
    $showModelBar = @(Get-ModelWindows $state.Model).Count -gt 0
    $newBundle = New-UsageIcon (Get-DisplayPercent $state.Model) $state.IsStale $ctx.Label $fiveHourPct $sevenDayPct $modelPct $showModelBar
    $ctx.NotifyIcon.Icon = $newBundle.Icon
    Remove-UsageIcon $ctx.IconBundle
    $ctx.IconBundle = $newBundle

    $tooltip = (Get-TooltipPrefix $ctx.Name) + (Get-TooltipBody $state $now)
    if ($tooltip.Length -gt 127) { $tooltip = $tooltip.Substring(0, 127) }
    $ctx.NotifyIcon.Text = $tooltip

    # 詳細メニュー: 5時間枠・週間枠は常に、モデル別の週間枠はあるぶんだけ出す。
    # Visible はメニューを開いていないと常に false を返すので、表示の切り替えは Available で行う
    $lines = @(Get-DetailLines $state.Model $now)
    for ($i = 0; $i -lt $ctx.DetailItems.Count; $i++) {
        $item = $ctx.DetailItems[$i]
        if ($i -lt $lines.Count) {
            $item.Text = $lines[$i]
            $item.Available = $true
        } else {
            $item.Available = $false
        }
    }
}

function Complete-UsageUpdate($ctx, $result) {
    $ok = Update-UsageState $ctx.State $result ([DateTimeOffset]::UtcNow)
    if ($ok) {
        if ($ctx.CachePath) { Save-UsageCache $ctx.CachePath $ctx.State.Model $ctx.State.LastSuccess }
        $providerLabel = if ($ctx.Provider -eq 'codex') { 'Codex' } else { 'Claude' }
        $notify = Get-ThresholdNotifications $ctx.State.Model $ctx.State.Notified $script:Config.NotifyThresholds $providerLabel
        $ctx.State.Notified = $notify.State
        if (@($notify.Messages).Count -gt 0) {
            $title = if ($ctx.Name) { '{0} Usage ({1})' -f $providerLabel, $ctx.Name } else { '{0} Usage' -f $providerLabel }
            $ctx.NotifyIcon.ShowBalloonTip(10000, $title, ($notify.Messages -join "`n"),
                [System.Windows.Forms.ToolTipIcon]::Warning)
        }
    }
    Update-TrayUi $ctx
}

function Start-ClaudeUsageFetch($ctx) {
    $exe = Resolve-ClaudeExecutable
    if ($null -eq $exe) {
        Complete-UsageUpdate $ctx @{ Ok = $false; ErrorText = 'claude コマンドが見つかりません' }
        return
    }
    $workDir = [System.IO.Path]::GetTempPath()
    if (-not (Test-Path -LiteralPath $workDir)) { $workDir = $env:USERPROFILE }

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = New-ClaudeUsageStartInfo $exe $ctx.ConfigDir $workDir
    try {
        [void]$proc.Start()
    } catch {
        $proc.Dispose()
        Complete-UsageUpdate $ctx @{ Ok = $false; ErrorText = 'claude の起動に失敗しました' }
        return
    }
    try { $proc.StandardInput.Close() } catch {}
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    [void]$proc.StandardError.ReadToEndAsync()  # パイプが詰まって止まらないよう読み捨てる
    $ctx.State.Fetching = $true

    # UI スレッドを塞がないよう、終了待ちは WinForms タイマーでポーリングする
    $startedAt = [DateTime]::UtcNow
    $capturedCtx = $ctx
    $watch = [System.Windows.Forms.Timer]::new()
    $watch.Interval = 500
    $watch.Add_Tick({
        $result = $null
        if (-not $proc.HasExited) {
            if (([DateTime]::UtcNow - $startedAt).TotalSeconds -lt 120) { return }
            try { $proc.Kill($true) } catch {}
            $result = @{ Ok = $false; ErrorText = 'claude /usage がタイムアウトしました' }
        }
        $watch.Stop()
        $watch.Dispose()
        if ($null -eq $result) {
            $stdout = if ($stdoutTask.Wait(3000)) { $stdoutTask.Result } else { '' }
            $result = ConvertFrom-ClaudeUsageOutput $stdout ([DateTimeOffset]::UtcNow)
        }
        $proc.Dispose()
        $capturedCtx.State.Fetching = $false
        Complete-UsageUpdate $capturedCtx $result
    }.GetNewClosure())
    $watch.Start()
}

function Update-UsageTick($ctx) {
    $ctx.Timer.Interval = [int]([timespan]::FromMinutes($script:Config.PollMinutes).TotalMilliseconds)
    if ($ctx.State.Fetching) { return }
    if ($ctx.Provider -eq 'codex') {
        Complete-UsageUpdate $ctx (Invoke-CodexUsageFetch)
    } else {
        Start-ClaudeUsageFetch $ctx
    }
}

function New-ProfileTrayIcon($ctx, [int]$initialDelayMs) {
    $ctx.NotifyIcon = [System.Windows.Forms.NotifyIcon]::new()
    $ctx.IconBundle = New-UsageIcon $null $true $ctx.Label
    $ctx.NotifyIcon.Icon = $ctx.IconBundle.Icon
    $providerLabel = if ($ctx.Provider -eq 'codex') { 'Codex' } else { 'Claude' }
    $ctx.NotifyIcon.Text = (Get-TooltipPrefix $ctx.Name) + "$providerLabel Usage: 取得中..."

    $menu = [System.Windows.Forms.ContextMenuStrip]::new()
    $detailItems = @()
    foreach ($i in 1..5) {
        $item = [System.Windows.Forms.ToolStripMenuItem]::new('—')
        $item.Enabled = $false
        $detailItems += $item
        [void]$menu.Items.Add($item)
    }
    $ctx.DetailItems = $detailItems
    [void]$menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())

    # $ctx をクロージャに固定(foreach のループ変数使い回しを避ける)
    $capturedCtx = $ctx
    $refreshItem = [System.Windows.Forms.ToolStripMenuItem]::new('今すぐ更新')
    $refreshItem.Add_Click({ Update-UsageTick $capturedCtx }.GetNewClosure())
    [void]$menu.Items.Add($refreshItem)
    $usageUrl = if ($ctx.Provider -eq 'codex') { 'https://chatgpt.com/codex/settings/usage' } else { 'https://claude.ai/settings/usage' }
    $openItemLabel = if ($ctx.Provider -eq 'codex') { 'ChatGPT の Codex 使用状況を開く' } else { 'claude.ai の使用状況を開く' }
    $openItem = [System.Windows.Forms.ToolStripMenuItem]::new($openItemLabel)
    $openItem.Add_Click({ Start-Process $usageUrl }.GetNewClosure())
    [void]$menu.Items.Add($openItem)
    [void]$menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())
    $exitItem = [System.Windows.Forms.ToolStripMenuItem]::new('終了')
    $exitItem.Add_Click({ [System.Windows.Forms.Application]::Exit() })
    [void]$menu.Items.Add($exitItem)
    $ctx.NotifyIcon.ContextMenuStrip = $menu
    $ctx.NotifyIcon.Visible = $true

    # 前回値があれば、初回取得を待たずに表示する
    if ($null -ne $ctx.State.Model) { Update-TrayUi $ctx }

    $timer = [System.Windows.Forms.Timer]::new()
    $timer.Interval = [Math]::Max(1, $initialDelayMs)  # 以降は Update-UsageTick が再設定
    $timer.Add_Tick({ Update-UsageTick $capturedCtx }.GetNewClosure())
    $ctx.Timer = $timer
    $ctx.Timer.Start()
}

function Start-UsageTray {
    $createdNew = $false
    $mutex = [System.Threading.Mutex]::new($true, (Get-TrayMutexName), [ref]$createdNew)
    if (-not $createdNew) { return }  # 二重起動: 黙って終了
    try {
        $script:Config = @{
            PollMinutes      = $PollMinutes
            NotifyThresholds = [double[]]@(ConvertTo-ThresholdList $NotifyThresholds)
            CacheRoot        = Join-Path $env:LOCALAPPDATA 'ai-usage-tray'
        }

        $profileDefs = Get-TrayProfiles $ClaudeProfile ([bool]$NoCodex) $env:USERPROFILE

        $index = 0
        $script:Contexts = foreach ($def in $profileDefs) {
            $ctx = New-ProfileContext $def
            $ctx.CachePath = Get-UsageCachePath $script:Config.CacheRoot $ctx.Name $ctx.Provider
            $cached = Read-UsageCache $ctx.CachePath
            if ($null -ne $cached) {
                $ctx.State.Model = $cached.Model
                $ctx.State.LastSuccess = $cached.SavedAt
            }
            # claude を同時に何本も起動すると重いので、初回取得を 20 秒ずつずらす
            New-ProfileTrayIcon $ctx (2000 + 20000 * $index)
            $index++
            $ctx
        }

        [System.Windows.Forms.Application]::Run([System.Windows.Forms.ApplicationContext]::new())
    } finally {
        foreach ($ctx in $script:Contexts) {
            if ($ctx.Timer) { $ctx.Timer.Stop(); $ctx.Timer.Dispose() }
            if ($ctx.NotifyIcon) { $ctx.NotifyIcon.Visible = $false; $ctx.NotifyIcon.Dispose() }
            Remove-UsageIcon $ctx.IconBundle
        }
        $mutex.ReleaseMutex()
        $mutex.Dispose()
    }
}

if ($LoadFunctionsOnly) { return }
Start-UsageTray
