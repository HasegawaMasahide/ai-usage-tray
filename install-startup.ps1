# install-startup.ps1
# ai-usage-tray をログオン時に自動起動するショートカットを登録/解除する。
param([switch]$Uninstall)

$startupDir = [Environment]::GetFolderPath('Startup')
$lnkPath = Join-Path $startupDir 'AiUsageTray.lnk'

if ($Uninstall) {
    if (Test-Path $lnkPath) {
        Remove-Item $lnkPath
        Write-Host "削除しました: $lnkPath"
    } else {
        Write-Host "ショートカットは存在しません: $lnkPath"
    }
    return
}

$scriptPath = Join-Path $PSScriptRoot 'ai-usage-tray.ps1'
if (-not (Test-Path $scriptPath)) { throw "本体が見つかりません: $scriptPath" }
$pwshPath = (Get-Command pwsh).Source
$conhostPath = Join-Path $env:SystemRoot 'System32\conhost.exe'

$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($lnkPath)
# pwsh を直接起動すると、既定のターミナルが Windows Terminal の環境ではコンソールが
# WT に引き渡されてウィンドウが出る(-WindowStyle Hidden では隠れない)。そのウィンドウを
# 閉じるとトレイごと終了してしまうため、conhost --headless 経由でウィンドウを持たない
# コンソールに載せる。
$shortcut.TargetPath = $conhostPath
$shortcut.Arguments = "--headless `"$pwshPath`" -NoProfile -File `"$scriptPath`""
$shortcut.WorkingDirectory = $PSScriptRoot
$shortcut.WindowStyle = 7  # 最小化起動
$shortcut.Description = 'Claude Code / Codex usage tray monitor'
$shortcut.Save()
Write-Host "登録しました: $lnkPath"
Write-Host '今すぐ起動する場合(ターミナルを閉じても終了しない):'
Write-Host "  explorer.exe `"$lnkPath`""
