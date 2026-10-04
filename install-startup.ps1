# install-startup.ps1
# ai-usage-tray をログオン時に自動起動するよう登録する。
#   -Start      登録に続けて、その場で常駐を始める(起動中なら入れ直す)
#   -Uninstall  常駐を止め、自動起動の登録を外す
#   -Reset      前回の指定を引き継がず、既定から始める
# 表示の指定(-PollMinutes / -NotifyThresholds / -ClaudeProfile / -NoCodex)は、ここで渡すと
# ショートカットに書き込まれ、以後の起動で毎回使われる。今回渡さなかった項目は前回の指定を引き継ぐ。
#
# 成否は終了コード(0 = 成功 / 1 = 失敗)と最終行の「RESULT: OK」「RESULT: NG」で判定する。
# 有効になった指定は「OPTIONS: ...」の行に出す。
#Requires -Version 7.0
param(
    [switch]$Uninstall,
    [switch]$Start,
    [switch]$Reset,
    [int]$PollMinutes,
    [string[]]$NotifyThresholds,
    [string[]]$ClaudeProfile,
    [switch]$NoCodex
)
$ErrorActionPreference = 'Stop'

# 本体を読み込むと同名のパラメータ変数が上書きされるので、先に控えておく
$opt = @{
    Uninstall        = [bool]$Uninstall
    Start            = [bool]$Start
    Reset            = [bool]$Reset
    PollMinutes      = $PollMinutes
    PollSpecified    = $PSBoundParameters.ContainsKey('PollMinutes')
    NotifyThresholds = $NotifyThresholds
    ClaudeProfile    = $ClaudeProfile
    NoCodex          = [bool]$NoCodex
}
$repoRoot = $PSScriptRoot
$scriptPath = Join-Path $repoRoot 'ai-usage-tray.ps1'
$lnkPath = Join-Path ([Environment]::GetFolderPath('Startup')) 'AiUsageTray.lnk'

function Stop-Tray {
    # 常駐を止め、止まったことを確かめる。止めた数を返す
    $procs = @(Get-TrayProcess)
    foreach ($p in $procs) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    $deadline = (Get-Date).AddSeconds(10)
    while ((Test-TrayRunning) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
    if (Test-TrayRunning) {
        throw 'ai-usage-tray が別の方法で起動されていて止められません。トレイのアイコンを右クリックして「終了」を選んでから、やり直してください。'
    }
    $procs.Count
}

try {
    if (-not (Test-Path -LiteralPath $scriptPath)) { throw "本体が見つかりません: $scriptPath" }

    # ZIP でダウンロードしたファイルには「インターネットから取得」の印が付き、実行ポリシーが
    # RemoteSigned だとログオン時の起動が黙って失敗する。導入するファイルに限って印を外す
    foreach ($name in 'ai-usage-tray.ps1', 'install-startup.ps1', 'doctor.ps1') {
        $file = Join-Path $repoRoot $name
        if ((Test-Path -LiteralPath $file) -and (Get-Item -LiteralPath $file -Stream Zone.Identifier -ErrorAction SilentlyContinue)) {
            Unblock-File -LiteralPath $file
            Write-Host "ダウンロード由来のブロックを解除しました: $name"
        }
    }

    . $scriptPath -LoadFunctionsOnly

    if ($opt.Uninstall) {
        $stopped = Stop-Tray
        if ($stopped -gt 0) { Write-Host "常駐を停止しました($stopped 個)" }
        if (Test-Path -LiteralPath $lnkPath) {
            Remove-Item -LiteralPath $lnkPath
            Write-Host "自動起動の登録を削除しました: $lnkPath"
        } else {
            Write-Host "自動起動は登録されていません: $lnkPath"
        }
        Write-Host 'RESULT: OK'
        exit 0
    }

    # ショートカットは本体の絶対パスを持つ。一時ディレクトリは消えるので導入先にできない
    $tempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd('\')
    if ([System.IO.Path]::GetFullPath($repoRoot).StartsWith($tempRoot + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "一時ディレクトリには導入できません: $repoRoot`n消えない場所(例: $env:USERPROFILE\tools\ai-usage-tray)に置き直してください。"
    }

    # 指定の検査(誤りはここで止める。常駐側で失敗すると画面に何も出ないため)
    if ($opt.PollSpecified -and $opt.PollMinutes -lt 5) { throw "PollMinutes は 5 以上で指定してください: $($opt.PollMinutes)" }

    # 今回渡されなかった項目は、前回の指定(今あるショートカット)を引き継ぐ。
    # 更新や入れ直しで指定を付け忘れても、設定が黙って消えないようにするため
    $previous = $null
    if (-not $opt.Reset -and (Test-Path -LiteralPath $lnkPath)) {
        $previous = ConvertFrom-TrayArgumentString ((New-Object -ComObject WScript.Shell).CreateShortcut($lnkPath)).Arguments
    }
    $effective = Merge-TrayOptions $previous @{
        PollMinutes      = if ($opt.PollSpecified) { $opt.PollMinutes } else { $null }
        NotifyThresholds = $opt.NotifyThresholds
        ClaudeProfile    = $opt.ClaudeProfile
        NoCodex          = $opt.NoCodex
    }
    foreach ($p in @(ConvertFrom-ClaudeProfileSpec $effective.ClaudeProfile $null)) {
        if (-not (Test-Path -LiteralPath $p.ConfigDir -PathType Container)) {
            $hint = if ($opt.ClaudeProfile) { '' } else { '(前回の指定を引き継いでいます。指定し直すか、-Reset を付けてください)' }
            throw "ClaudeProfile の設定ディレクトリがありません: $($p.ConfigDir) $hint"
        }
    }
    $trayArgs = ConvertTo-TrayArgumentString ([int]$effective.PollMinutes) $effective.NotifyThresholds $effective.ClaudeProfile $effective.NoCodex

    # PATH 上の pwsh を優先する(ストア版の実体パスは更新のたびに変わるため)
    $pwshPath = (Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $pwshPath) { $pwshPath = (Get-Process -Id $PID).Path }

    # pwsh を直接起動すると、既定のターミナルが Windows Terminal の環境ではウィンドウが出て
    # (-WindowStyle Hidden でも隠れない)、それを閉じるとトレイごと終了する。
    # conhost --headless 経由で、ウィンドウを持たないコンソールに載せる
    $arguments = ('--headless "{0}" -NoProfile -File "{1}" {2}' -f $pwshPath, $scriptPath, $trayArgs).TrimEnd()
    # ショートカットの引数は 1023 文字までで、超えた分は黙って切り捨てられる。
    # 切れた指定のまま登録すると常駐が何も表示せずに終了するので、ここで止める
    if ($arguments.Length -gt 1023) {
        throw ("指定が長すぎます(引数が {0} 文字。上限は 1023 文字)。-ClaudeProfile の数を減らすか、設定ディレクトリを " -f $arguments.Length) +
            "$env:USERPROFILE\.claude-profiles\<名前> に置いて自動検出を使ってください。"
    }
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($lnkPath)
    $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\conhost.exe'
    $shortcut.Arguments = $arguments
    $shortcut.WorkingDirectory = $repoRoot
    $shortcut.WindowStyle = 7  # 最小化起動
    $shortcut.Description = 'Claude Code / Codex usage tray monitor'
    $shortcut.Save()
    Write-Host "自動起動を登録しました: $lnkPath"
    Write-Host ('OPTIONS: ' + $(if ($trayArgs) { $trayArgs } else { '(default)' }))

    if ($opt.Start) {
        $stopped = Stop-Tray
        if ($stopped -gt 0) { Write-Host "起動中の常駐を停止しました($stopped 個)" }
        # explorer.exe 経由で起動すると、このターミナルを閉じても終了しない
        Start-Process -FilePath explorer.exe -ArgumentList ('"{0}"' -f $lnkPath)
        $deadline = (Get-Date).AddSeconds(60)
        while (-not (Test-TrayRunning) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
        if (-not (Test-TrayRunning)) {
            throw "常駐の開始を確認できませんでした。原因は次で調べられます: pwsh -NoProfile -File `"$(Join-Path $repoRoot 'doctor.ps1')`""
        }
        $procId = (Get-TrayProcess | Select-Object -First 1).ProcessId
        Write-Host "常駐を開始しました(PID $procId)。最初の数字が出るまで 1〜2 分かかります"
    } elseif (Test-TrayRunning) {
        Write-Host '常駐中のものには、まだ反映されていません。反映するには -Start を付けて実行してください'
    } else {
        Write-Host '常駐はまだ始めていません。今すぐ始めるには -Start を付けて実行してください'
    }
    Write-Host 'RESULT: OK'
    exit 0
} catch {
    Write-Host "エラー: $($_.Exception.Message)"
    Write-Host 'RESULT: NG'
    exit 1
}
