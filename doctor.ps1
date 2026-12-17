# doctor.ps1
# ai-usage-tray の前提条件と導入後の状態を点検する。
#   -Check Prerequisites  導入前の確認(CLI が使えるか、使用率を取得できるか)
#   -Check Installation   導入後の確認(自動起動の登録、常駐、最初の取得)
#   -Check All            両方(既定)
#
# 出力は 1 項目 1 行で「[状態] 項目名  詳細」。状態は OK / NG / WARN / SKIP。
# 合否は終了コード(0 = NG なし / 1 = NG あり)と最終行の「RESULT: OK」「RESULT: NG (項目名...)」で判定する。
# 項目ごとの意味と対処は AGENTS.md の表にある。詳細欄は文字化けを避けるため英数字で出す。
#Requires -Version 7.0
param(
    [ValidateSet('All', 'Prerequisites', 'Installation')]
    [string]$Check = 'All',
    [string[]]$ClaudeProfile,
    [switch]$NoCodex,
    # 導入後の点検で、最初の取得を待つ秒数。0 ならアカウントの数から決める(4 分以上)
    [int]$WaitSeconds = 0,
    [switch]$Json
)

# 本体を読み込むと同名のパラメータ変数が上書きされるので、先に控えておく
$opt = @{
    Check         = $Check
    ClaudeProfile = $ClaudeProfile
    NoCodex       = [bool]$NoCodex
    WaitSeconds   = $WaitSeconds
    Json          = [bool]$Json
}
$repoRoot = $PSScriptRoot
$scriptPath = Join-Path $repoRoot 'ai-usage-tray.ps1'
$lnkPath = Join-Path ([Environment]::GetFolderPath('Startup')) 'AiUsageTray.lnk'
. $scriptPath -LoadFunctionsOnly

$results = [System.Collections.Generic.List[object]]::new()

function Add-Result([string]$id, [string]$status, [string]$detail) {
    $results.Add([pscustomobject]@{ id = $id; status = $status; detail = $detail })
    if (-not $opt.Json) { Write-Host ('{0,-6} {1,-24} {2}' -f "[$status]", $id, $detail) }
}

function Format-UsageSummary($model) {
    $pct = { param($w) if ($null -eq $w -or $null -eq $w.Utilization) { '?' } else { '{0}%' -f [Math]::Round($w.Utilization) } }
    $text = 'session={0} week={1}' -f (& $pct $model.FiveHour), (& $pct $model.SevenDay)
    # モデル別の週間枠(Fable など)があれば続けて出す。空白を含む名前は詰める
    foreach ($o in Get-ModelWindows $model) {
        $text += ' {0}={1}' -f ((Get-WindowShortLabel $o.Label) -replace '\s', ''), (& $pct $o)
    }
    $text
}

function Get-ProfileLabelForCheck($profileDef) {
    if ([string]::IsNullOrEmpty($profileDef.Name)) { 'default' } else { $profileDef.Name }
}

function Get-CacheCheckId($profileDef) {
    if ($profileDef.Provider -eq 'codex') { 'codex-cache' } else { 'claude-cache:' + (Get-ProfileLabelForCheck $profileDef) }
}

function Invoke-ClaudeUsageOnce([string]$exe, [string]$configDir, [int]$timeoutSec = 120) {
    # トレイと同じコマンドを 1 回だけ、終わるまで待って実行する
    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = New-ClaudeUsageStartInfo $exe $configDir ([System.IO.Path]::GetTempPath())
    try { [void]$proc.Start() } catch { return @{ Ok = $false; ErrorText = 'start-failed: could not start claude' } }
    try {
        try { $proc.StandardInput.Close() } catch {}
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        [void]$proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($timeoutSec * 1000)) {
            try { $proc.Kill($true) } catch {}
            return @{ Ok = $false; ErrorText = "timed-out: claude /usage did not finish in $timeoutSec s" }
        }
        $stdout = if ($stdoutTask.Wait(3000)) { $stdoutTask.Result } else { '' }
        ConvertFrom-ClaudeUsageOutput $stdout ([DateTimeOffset]::UtcNow)
    } finally { $proc.Dispose() }
}

function Get-InstalledOptions {
    # 自動起動のショートカットがあれば、導入時の指定を読み戻す
    if (-not (Test-Path -LiteralPath $lnkPath)) { return $null }
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($lnkPath)
    $parsed = ConvertFrom-TrayArgumentString $shortcut.Arguments
    $parsed.RawArguments = $shortcut.Arguments
    $parsed
}

function Test-Prerequisites($profiles) {
    Add-Result 'pwsh' 'OK' ('{0} ({1})' -f $PSVersionTable.PSVersion, (Get-Process -Id $PID).Path)

    # ログオン時の起動に効くのは Process スコープを除いた実行ポリシー
    $effective = 'RemoteSigned'
    foreach ($scope in 'MachinePolicy', 'UserPolicy', 'CurrentUser', 'LocalMachine') {
        $policy = Get-ExecutionPolicy -Scope $scope
        if ($policy -ne 'Undefined') { $effective = "$policy"; break }
    }
    $blocked = [bool](Get-Item -LiteralPath $scriptPath -Stream Zone.Identifier -ErrorAction SilentlyContinue)
    if ($effective -in 'Restricted', 'AllSigned') {
        Add-Result 'execution-policy' 'NG' "$effective blocks unsigned scripts at logon"
    } elseif ($blocked -and $effective -eq 'RemoteSigned') {
        Add-Result 'execution-policy' 'NG' 'scripts are marked as downloaded (Zone.Identifier). install-startup.ps1 unblocks them'
    } else {
        Add-Result 'execution-policy' 'OK' $effective
    }

    $claudeExe = Resolve-CliCommand 'claude'
    if ($claudeExe) { Add-Result 'claude-cli' 'OK' $claudeExe } else { Add-Result 'claude-cli' 'NG' 'claude not found on PATH' }

    foreach ($p in @($profiles | Where-Object Provider -ne 'codex')) {
        $id = 'claude-usage:' + (Get-ProfileLabelForCheck $p)
        if (-not $claudeExe) { Add-Result $id 'SKIP' 'claude not found'; continue }
        if ($p.ConfigDir -and -not (Test-Path -LiteralPath $p.ConfigDir -PathType Container)) {
            Add-Result $id 'NG' "config dir not found: $($p.ConfigDir)"
            continue
        }
        $r = Invoke-ClaudeUsageOnce $claudeExe $p.ConfigDir
        if ($r.Ok) {
            Add-Result $id 'OK' (Format-UsageSummary $r.Model)
        } else {
            $detail = switch ($r.ErrorCode) {
                'no-subscription-login' { 'no-subscription-login: /usage returned no limits (not logged in, or using an API key)' }
                'unreadable-output'     { 'unreadable-output: claude /usage did not return JSON' }
                'unexpected-output'     { 'unexpected-output: ' + $r.ErrorText }
                default                 { "$($r.ErrorText)" }
            }
            Add-Result $id 'NG' $detail
        }
    }

    if ($opt.NoCodexEffective) {
        Add-Result 'codex-cli' 'SKIP' 'disabled by -NoCodex'
    } elseif (@($profiles | Where-Object Provider -eq 'codex').Count -eq 0) {
        Add-Result 'codex-cli' 'SKIP' 'no %USERPROFILE%\.codex\auth.json (Codex is optional)'
    } else {
        $codexExe = Resolve-CliCommand 'codex'
        if (-not $codexExe) {
            Add-Result 'codex-cli' 'NG' 'auth.json exists but codex not found on PATH'
        } else {
            Add-Result 'codex-cli' 'OK' $codexExe
            $r = Invoke-CodexUsageFetch
            if (-not $r.Ok) {
                # Codex 側の通信が一時的に失敗することがあるので、1 回だけやり直す
                Start-Sleep -Seconds 3
                $r = Invoke-CodexUsageFetch
            }
            if ($r.Ok) {
                Add-Result 'codex-usage' 'OK' (Format-UsageSummary $r.Model)
            } else {
                Add-Result 'codex-usage' 'NG' ('{0}: {1}' -f $r.ErrorCode, $r.ErrorDetail).TrimEnd(' ', ':')
            }
        }
    }
}

function Test-Installation($profiles, $installed) {
    if ($null -eq $installed) {
        Add-Result 'startup' 'NG' "not registered: $lnkPath"
    } elseif (-not $installed.ScriptPath -or -not (Test-Path -LiteralPath $installed.ScriptPath)) {
        Add-Result 'startup' 'NG' "shortcut points to a missing file: $($installed.ScriptPath) (moved or deleted). Re-run install-startup.ps1 -Start from this copy; options are kept"
    } elseif ($installed.ScriptPath -ine $scriptPath) {
        Add-Result 'startup' 'WARN' "registered for another copy: $($installed.ScriptPath) (this copy: $scriptPath)"
    } else {
        Add-Result 'startup' 'OK' $installed.RawArguments
    }

    $proc = Get-TrayProcess | Select-Object -First 1
    if (-not (Test-TrayRunning)) {
        Add-Result 'process' 'NG' 'not running'
        foreach ($p in $profiles) { Add-Result (Get-CacheCheckId $p) 'SKIP' 'tray is not running' }
        return
    }
    $startedAt = if ($proc) { $proc.CreationDate } else { $null }
    Add-Result 'process' 'OK' $(if ($proc) { 'PID {0}, started {1:yyyy-MM-dd HH:mm:ss}' -f $proc.ProcessId, $startedAt } else { 'running (started outside the shortcut)' })

    # 最初の取得が済むと、アカウントごとのキャッシュが書かれる。起動直後なら済むまで待つ
    $cacheRoot = Join-Path $env:LOCALAPPDATA 'ai-usage-tray'
    $pollMinutes = if ($installed -and $installed.PollMinutes) { [Math]::Max(5, $installed.PollMinutes) } else { 10 }
    $maxAge = [timespan]::FromMinutes(2 * $pollMinutes + 5)
    $isFresh = {
        param($p)
        $file = Get-Item -LiteralPath (Get-UsageCachePath $cacheRoot $p.Name $p.Provider) -ErrorAction SilentlyContinue
        $file -and ($null -eq $startedAt -or $file.LastWriteTime -ge $startedAt) -and ((Get-Date) - $file.LastWriteTime) -le $maxAge
    }
    if ($startedAt) {
        # 初回の取得はアカウントごとに 20 秒ずつずらして始まるので、数が多いほど長く待つ。
        # claude の起動は遅いと 1 回 100 秒近くかかる(実測)ので、余裕を持たせる
        $waitSeconds = if ($opt.WaitSeconds -gt 0) { $opt.WaitSeconds } else { [Math]::Max(240, 120 + 30 * @($profiles).Count) }
        $deadline = $startedAt.AddSeconds($waitSeconds)
        while ((Get-Date) -lt $deadline -and @($profiles | Where-Object { -not (& $isFresh $_) }).Count -gt 0) {
            Start-Sleep -Seconds 3
        }
    }
    foreach ($p in $profiles) {
        $id = Get-CacheCheckId $p
        # icon= は、そのアカウントのアイコンに出る文字(number は、文字ではなく使用率の数字が出るという意味)
        $icon = 'icon=' + $(if ($p.Label) { $p.Label } else { 'number' })
        $file = Get-Item -LiteralPath (Get-UsageCachePath $cacheRoot $p.Name $p.Provider) -ErrorAction SilentlyContinue
        if (& $isFresh $p) {
            $cached = Read-UsageCache $file.FullName
            Add-Result $id 'OK' ('{0}, {1}, updated {2:HH:mm:ss}' -f $icon, (Format-UsageSummary $cached.Model), $file.LastWriteTime)
        } elseif ($file) {
            Add-Result $id 'NG' ('{0}, not updated since {1:yyyy-MM-dd HH:mm:ss}' -f $icon, $file.LastWriteTime)
        } else {
            Add-Result $id 'NG' "$icon, no usage fetched yet"
        }
    }

    # 新しいアイコンは Windows が「隠れているインジケーター」に入れることがある(分かる範囲で知らせる)
    try {
        $entries = @(Get-ChildItem 'HKCU:\Control Panel\NotifyIconSettings' -ErrorAction Stop |
                ForEach-Object { Get-ItemProperty -LiteralPath $_.PSPath } |
                Where-Object { $_.ExecutablePath -match 'pwsh\.exe$' -and $_.InitialTooltip -match 'Usage' })
        $hidden = @($entries | Where-Object { $_.IsPromoted -ne 1 }).Count
        if ($entries.Count -eq 0) {
            Add-Result 'tray-visibility' 'WARN' 'unknown. Icons may be in the hidden-icons area (^) of the taskbar'
        } elseif ($hidden -gt 0) {
            Add-Result 'tray-visibility' 'WARN' "$hidden of $($entries.Count) icons may be in the hidden-icons area (^) of the taskbar"
        } else {
            Add-Result 'tray-visibility' 'OK' 'icons are set to show on the taskbar'
        }
    } catch {
        Add-Result 'tray-visibility' 'WARN' 'unknown. Icons may be in the hidden-icons area (^) of the taskbar'
    }
}

# --- 実行 --------------------------------------------------------------------

# 表示するアカウントの指定: 明示されていればそれを、無ければ導入時の指定(ショートカット)を使う
$installed = Get-InstalledOptions
$explicit = $opt.ClaudeProfile -or $opt.NoCodex
$claudeProfileSpec = if ($explicit) { $opt.ClaudeProfile } elseif ($installed) { $installed.ClaudeProfile } else { $null }
$opt.NoCodexEffective = if ($explicit) { $opt.NoCodex } elseif ($installed) { $installed.NoCodex } else { $false }

$profiles = $null
try {
    $profiles = @(Get-TrayProfiles $claudeProfileSpec $opt.NoCodexEffective $env:USERPROFILE)
} catch {
    Add-Result 'options' 'NG' 'invalid -ClaudeProfile. Use name=path (letters, digits, - and _ in the name)'
}

if ($null -ne $profiles) {
    if ($opt.Check -in 'All', 'Prerequisites') { Test-Prerequisites $profiles }
    if ($opt.Check -in 'All', 'Installation') { Test-Installation $profiles $installed }
}

$failed = @($results | Where-Object status -eq 'NG' | ForEach-Object id)
$summary = if ($failed.Count -eq 0) { 'RESULT: OK' } else { 'RESULT: NG ({0})' -f ($failed -join ', ') }
if ($opt.Json) {
    [pscustomobject]@{ result = $(if ($failed.Count -eq 0) { 'OK' } else { 'NG' }); failed = $failed; checks = $results } | ConvertTo-Json -Depth 4
} else {
    Write-Host $summary
}
exit $(if ($failed.Count -eq 0) { 0 } else { 1 })
