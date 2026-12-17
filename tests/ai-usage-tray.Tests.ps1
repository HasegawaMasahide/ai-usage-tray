BeforeAll {
    $scriptPath = Join-Path $PSScriptRoot '..' 'ai-usage-tray.ps1'
    . $scriptPath -LoadFunctionsOnly

    # `claude -p /usage --output-format json` の実出力(2026-09 時点)を元にしたサンプル
    $script:tokyo = [TimeZoneInfo]::FindSystemTimeZoneById('Asia/Tokyo')
    $script:now = [DateTimeOffset]::new([datetime]::new(2026, 9, 25, 12, 0, 0), [timespan]::FromHours(9))
    $script:usageText = @'
You are currently using your subscription to power your Claude Code usage

Current session: 13% used · resets Sep 25, 10:30pm (Asia/Tokyo)
Current week (all models): 41% used · resets Sep 28, 4pm (Asia/Tokyo)
Current week (Fable): 15% used · resets Sep 28, 4pm (Asia/Tokyo)

What's contributing to your limits usage?
Last 24h · 1336 requests · 3 sessions
  85% of your usage was at >150k context
'@
}

Describe 'ConvertTo-ThresholdList' {
    It 'pwsh -File 経由の "80,95"(1 個の文字列)を 2 つの数値に分ける' {
        ConvertTo-ThresholdList @('80,95') | Should -Be @(80, 95)
    }
    It 'PowerShell 内から配列で渡しても同じ結果になる' {
        ConvertTo-ThresholdList @('95', '80') | Should -Be @(80, 95)
    }
    It '1 個だけでも配列で返す' {
        $r = @(ConvertTo-ThresholdList @('70'))
        $r.Count | Should -Be 1
        $r[0] | Should -Be 70
    }
    It '数値でない・範囲外の値はエラーにする(8095 のような誤解釈を黙って通さない)' {
        { ConvertTo-ThresholdList @('abc') } | Should -Throw
        { ConvertTo-ThresholdList @('8095') } | Should -Throw
        { ConvertTo-ThresholdList @('0') } | Should -Throw
    }
}

Describe 'ConvertFrom-ClaudeProfileSpec' {
    It '名前=ディレクトリ をカンマ区切りの 1 文字列からも読む' {
        $p = @(ConvertFrom-ClaudeProfileSpec @('work=D:\claude work,home=C:\x\') 'C:\Users\me\.claude')
        $p.Name | Should -Be @('work', 'home')
        $p[0].ConfigDir | Should -Be 'D:\claude work'
        $p[1].ConfigDir | Should -Be 'C:\x'
        $p[0].Provider | Should -Be 'claude'
    }
    It '既定の ~/.claude を指したら ConfigDir は null(CLAUDE_CONFIG_DIR を付けない)' {
        $p = @(ConvertFrom-ClaudeProfileSpec @('main=C:\Users\me\.claude\') 'C:\Users\me\.claude')
        $p[0].ConfigDir | Should -BeNullOrEmpty
    }
    It '形式の誤り・予約名・重複はエラーにする' {
        { ConvertFrom-ClaudeProfileSpec @('nopath') $null } | Should -Throw
        { ConvertFrom-ClaudeProfileSpec @('=C:\x') $null } | Should -Throw
        { ConvertFrom-ClaudeProfileSpec @('codex=C:\x') $null } | Should -Throw
        { ConvertFrom-ClaudeProfileSpec @('a b=C:\x') $null } | Should -Throw
        { ConvertFrom-ClaudeProfileSpec @('a=C:\x,a=C:\y') $null } | Should -Throw
    }
    It '指定なしなら空' {
        @(ConvertFrom-ClaudeProfileSpec $null $null).Count | Should -Be 0
    }
}

Describe 'ConvertTo-TrayArgumentString / ConvertFrom-TrayArgumentString' {
    It '指定が無ければ空文字' {
        ConvertTo-TrayArgumentString 0 $null $null $false | Should -Be ''
    }
    It '指定したものだけを -File で正しく届く形で並べる' {
        ConvertTo-TrayArgumentString 15 @('95', '80') @('work=D:\claude work', 'home=C:\x') $true |
            Should -Be '-PollMinutes 15 -NotifyThresholds 80,95 -ClaudeProfile "work=D:\claude work,home=C:\x" -NoCodex'
    }
    It 'ショートカットの引数から導入時の指定を読み戻せる' {
        $trayArgs = ConvertTo-TrayArgumentString 15 @('80,95') @('work=D:\claude work') $true
        $o = ConvertFrom-TrayArgumentString ('--headless "C:\Program Files\PowerShell\7\pwsh.exe" -NoProfile -File "C:\t\ai-usage-tray.ps1" ' + $trayArgs)
        $o.ScriptPath | Should -Be 'C:\t\ai-usage-tray.ps1'
        $o.PollMinutes | Should -Be 15
        $o.ClaudeProfile | Should -Be @('work=D:\claude work')
        $o.NoCodex | Should -BeTrue
        ConvertTo-ThresholdList $o.NotifyThresholds | Should -Be @(80, 95)
    }
    It '指定なしのショートカットは、どの項目も未指定として読む' {
        $o = ConvertFrom-TrayArgumentString '--headless "C:\p\pwsh.exe" -NoProfile -File "C:\t\ai-usage-tray.ps1"'
        $o.PollMinutes | Should -BeNullOrEmpty
        $o.NotifyThresholds | Should -BeNullOrEmpty
        $o.ClaudeProfile | Should -BeNullOrEmpty
        $o.NoCodex | Should -BeFalse
    }
}

Describe 'Merge-TrayOptions' {
    BeforeAll {
        $script:prev = @{ PollMinutes = 30; NotifyThresholds = @('70,90'); ClaudeProfile = @('work=D:\w'); NoCodex = $true }
        $script:none = @{ PollMinutes = $null; NotifyThresholds = $null; ClaudeProfile = $null; NoCodex = $false }
    }
    It '今回なにも指定しなければ、前回の指定をすべて引き継ぐ(更新・入れ直しで設定が消えない)' {
        $m = Merge-TrayOptions $script:prev $script:none
        $m.PollMinutes | Should -Be 30
        $m.NotifyThresholds | Should -Be @('70,90')
        $m.ClaudeProfile | Should -Be @('work=D:\w')
        $m.NoCodex | Should -BeTrue
    }
    It '今回指定した項目だけを置き換える' {
        $m = Merge-TrayOptions $script:prev @{ PollMinutes = 15; NotifyThresholds = $null; ClaudeProfile = $null; NoCodex = $false }
        $m.PollMinutes | Should -Be 15
        $m.ClaudeProfile | Should -Be @('work=D:\w')
        $m.NoCodex | Should -BeTrue
    }
    It '前回が無い(初回、または -Reset)なら今回の指定だけを使う' {
        $m = Merge-TrayOptions $null @{ PollMinutes = 15; NotifyThresholds = $null; ClaudeProfile = $null; NoCodex = $false }
        $m.PollMinutes | Should -Be 15
        $m.ClaudeProfile | Should -BeNullOrEmpty
        $m.NoCodex | Should -BeFalse
    }
}

Describe 'Select-CliCandidate' {
    It '.exe を最優先し、拡張子なしのシムは選ばない' {
        Select-CliCandidate @('C:\n\codex', 'C:\n\codex.cmd', 'C:\b\codex.exe') | Should -Be 'C:\b\codex.exe'
        Select-CliCandidate @('C:\n\codex', 'C:\n\codex.cmd') | Should -Be 'C:\n\codex.cmd'
        Select-CliCandidate @('C:\n\codex', 'C:\n\codex.ps1') | Should -BeNullOrEmpty
        Select-CliCandidate @() | Should -BeNullOrEmpty
    }
}

Describe 'Get-TrayProfiles' {
    BeforeAll {
        $script:fakeHome = Join-Path $TestDrive 'home'
        New-Item -ItemType Directory -Path (Join-Path $script:fakeHome '.claude-profiles\company') -Force | Out-Null
        Set-Content (Join-Path $script:fakeHome '.claude-profiles\company\.credentials.json') 'x'
        New-Item -ItemType Directory -Path (Join-Path $script:fakeHome '.codex') -Force | Out-Null
        Set-Content (Join-Path $script:fakeHome '.codex\auth.json') 'x'
    }
    It '指定なしなら自動検出した Claude のアカウントと Codex' {
        (Get-TrayProfiles $null $false $script:fakeHome).Name | Should -Be @('company', 'codex')
    }
    It '-NoCodex なら Codex を含めない' {
        (Get-TrayProfiles $null $true $script:fakeHome).Name | Should -Be @('company')
    }
    It '-ClaudeProfile を指定したら自動検出の代わりにそれを使う' {
        $p = @(Get-TrayProfiles @('work=D:\w') $true $script:fakeHome)
        $p.Name | Should -Be @('work')
        $p[0].ConfigDir | Should -Be 'D:\w'
    }
}

Describe 'Get-IconColor' {
    It '60%未満は Green / 60-85% は Yellow / 85%超は Red / null は Gray' {
        Get-IconColor 59.9 | Should -Be 'Green'
        Get-IconColor 60 | Should -Be 'Yellow'
        Get-IconColor 85 | Should -Be 'Yellow'
        Get-IconColor 85.1 | Should -Be 'Red'
        Get-IconColor $null | Should -Be 'Gray'
    }
}

Describe 'Get-DisplayPercent' {
    It '5h と週の大きい方を返す' {
        $model = [pscustomobject]@{
            FiveHour = [pscustomobject]@{ Utilization = 20.0 }
            SevenDay = [pscustomobject]@{ Utilization = 70.0 }
        }
        Get-DisplayPercent $model | Should -Be 70.0
    }
    It '欠損・モデル null でも落ちない' {
        Get-DisplayPercent ([pscustomobject]@{ FiveHour = $null; SevenDay = $null }) | Should -BeNullOrEmpty
        Get-DisplayPercent $null | Should -BeNullOrEmpty
    }
    It 'モデル別の週間枠(Fable など)も含めて最大を返す' {
        $model = [pscustomobject]@{
            FiveHour = [pscustomobject]@{ Utilization = 8.0 }
            SevenDay = [pscustomobject]@{ Utilization = 56.0 }
            Others   = @([pscustomobject]@{ Label = '週間 (Fable)'; Utilization = 100.0 })
        }
        Get-DisplayPercent $model | Should -Be 100.0
    }
}

Describe 'Get-WindowShortLabel' {
    It '週間 (モデル名) からモデル名だけを取り出す' {
        Get-WindowShortLabel '週間 (Fable)' | Should -Be 'Fable'
        Get-WindowShortLabel '週間 (Claude Design)' | Should -Be 'Claude Design'
    }
    It '形が違えばそのまま返す' {
        Get-WindowShortLabel 'Fable' | Should -Be 'Fable'
    }
}

Describe 'Get-ModelWeekPercent' {
    BeforeAll {
        $script:mwNow = [DateTimeOffset]::new([datetime]::Today.AddHours(12))
    }
    It 'モデル別の週間枠のうち最大を返し、リセット時刻を過ぎた枠は除く' {
        $model = [pscustomobject]@{
            FiveHour = $null; SevenDay = $null
            Others   = @(
                [pscustomobject]@{ Label = '週間 (Fable)'; Utilization = 40.0; ResetsAt = $script:mwNow.AddDays(1) },
                [pscustomobject]@{ Label = '週間 (Opus)'; Utilization = 90.0; ResetsAt = $script:mwNow.AddHours(-1) }
            )
        }
        Get-ModelWeekPercent $model $script:mwNow | Should -Be 40.0
    }
    It 'モデル別の枠が無ければ null' {
        Get-ModelWeekPercent ([pscustomobject]@{ FiveHour = $null; SevenDay = $null; Others = @() }) $script:mwNow | Should -BeNullOrEmpty
        Get-ModelWeekPercent $null $script:mwNow | Should -BeNullOrEmpty
    }
}

Describe 'ConvertFrom-UsageResetText' {
    It '日付と時刻(分なし)をタイムゾーン付きで読む' {
        $t = ConvertFrom-UsageResetText 'Sep 28, 4pm (Asia/Tokyo)' $script:now
        $t | Should -Be ([DateTimeOffset]::new([datetime]::new(2026, 9, 28, 16, 0, 0), [timespan]::FromHours(9)))
    }
    It '分ありの時刻を読む' {
        $t = ConvertFrom-UsageResetText 'Sep 25, 10:30pm (Asia/Tokyo)' $script:now
        $t | Should -Be ([DateTimeOffset]::new([datetime]::new(2026, 9, 25, 22, 30, 0), [timespan]::FromHours(9)))
    }
    It '12am は 0 時、12pm は 12 時' {
        (ConvertFrom-UsageResetText 'Sep 26, 12am (Asia/Tokyo)' $script:now).Hour | Should -Be 0
        (ConvertFrom-UsageResetText 'Sep 26, 12pm (Asia/Tokyo)' $script:now).Hour | Should -Be 12
    }
    It '別のタイムゾーンでも UTC 上の時刻は正しい' {
        $t = ConvertFrom-UsageResetText 'Sep 28, 4pm (UTC)' $script:now
        $t.UtcDateTime | Should -Be ([datetime]::new(2026, 9, 28, 16, 0, 0))
    }
    It '年またぎ(12月に 1月の日付)は翌年とみなす' {
        $dec = [DateTimeOffset]::new([datetime]::new(2026, 12, 30, 12, 0, 0), [timespan]::FromHours(9))
        (ConvertFrom-UsageResetText 'Jan 2, 5am (Asia/Tokyo)' $dec).Year | Should -Be 2027
    }
    It '日付が無ければ今日、過ぎていれば明日' {
        (ConvertFrom-UsageResetText '10:30pm (Asia/Tokyo)' $script:now).Day | Should -Be 25
        (ConvertFrom-UsageResetText '9am (Asia/Tokyo)' $script:now).Day | Should -Be 26
    }
    It '読めない文字列や存在しない日付は null' {
        ConvertFrom-UsageResetText 'tomorrow' $script:now | Should -BeNullOrEmpty
        ConvertFrom-UsageResetText 'Feb 30, 4pm (Asia/Tokyo)' $script:now | Should -BeNullOrEmpty
    }
}

Describe 'ConvertFrom-ClaudeUsageText' {
    It 'セッション・週間(全モデル)・モデル別の週間枠を読み分ける' {
        $model = ConvertFrom-ClaudeUsageText $script:usageText $script:now
        $model.FiveHour.Utilization | Should -Be 13
        $model.FiveHour.ResetsAt.Hour | Should -Be 22
        $model.SevenDay.Utilization | Should -Be 41
        @($model.Others).Count | Should -Be 1
        $model.Others[0].Label | Should -Be '週間 (Fable)'
        $model.Others[0].Utilization | Should -Be 15
    }
    It 'リセット時刻が無い行(枠が始まっていない)も読む' {
        $model = ConvertFrom-ClaudeUsageText "Current session: 0% used`nCurrent week (all models): 59% used · resets Sep 28, 5am (Asia/Tokyo)" $script:now
        $model.FiveHour.Utilization | Should -Be 0
        $model.FiveHour.ResetsAt | Should -BeNullOrEmpty
        $model.SevenDay.Utilization | Should -Be 59
    }
    It '小数の%も読む' {
        (ConvertFrom-ClaudeUsageText 'Current session: 12.5% used' $script:now).FiveHour.Utilization | Should -Be 12.5
    }
    It '使用率とリセット時刻の間に経過の項目が挟まっても読む(2026-12 時点の書式)' {
        $now = [DateTimeOffset]::new([datetime]::new(2026, 12, 16, 20, 40, 0), [timespan]::FromHours(9))
        $text = @'
You are currently using your subscription to power your Claude Code usage

Current session: 3% used · 16m of 5h · resets Dec 17, 1:20am (Asia/Tokyo)
Current week (all models): 21% used · day 3 of 7 · resets Dec 21, 5am (Asia/Tokyo)
Current week (Fable): 19% used · resets Dec 21, 5am (Asia/Tokyo)

What's contributing to your usage?
Last 24h · 1419 requests · 5 sessions
'@
        $model = ConvertFrom-ClaudeUsageText $text $now
        $model.FiveHour.Utilization | Should -Be 3
        $model.FiveHour.ResetsAt | Should -Be ([DateTimeOffset]::new([datetime]::new(2026, 12, 17, 1, 20, 0), [timespan]::FromHours(9)))
        $model.SevenDay.Utilization | Should -Be 21
        $model.SevenDay.ResetsAt | Should -Be ([DateTimeOffset]::new([datetime]::new(2026, 12, 21, 5, 0, 0), [timespan]::FromHours(9)))
        @($model.Others).Count | Should -Be 1
        $model.Others[0].Label | Should -Be '週間 (Fable)'
        $model.Others[0].Utilization | Should -Be 19
    }
    It '経過の項目だけでリセット時刻が無い行も読む' {
        $model = ConvertFrom-ClaudeUsageText 'Current session: 0% used · 0m of 5h' $script:now
        $model.FiveHour.Utilization | Should -Be 0
        $model.FiveHour.ResetsAt | Should -BeNullOrEmpty
    }
    It '使用率の行が無ければ null' {
        ConvertFrom-ClaudeUsageText 'Not logged in · Please run /login' $script:now | Should -BeNullOrEmpty
    }
}

Describe 'ConvertFrom-ClaudeUsageOutput' {
    It 'JSON の result から使用率を取り出す' {
        $json = @{ type = 'result'; is_error = $false; num_turns = 0; result = $script:usageText } | ConvertTo-Json -Compress
        $r = ConvertFrom-ClaudeUsageOutput $json $script:now
        $r.Ok | Should -BeTrue
        $r.Model.SevenDay.Utilization | Should -Be 41
    }
    It 'JSON の前に余計な行があっても読める' {
        $json = "warning: something`n" + (@{ is_error = $false; result = $script:usageText } | ConvertTo-Json -Compress)
        (ConvertFrom-ClaudeUsageOutput $json $script:now).Ok | Should -BeTrue
    }
    It '使用率が無い結果は、先頭行をエラー文にする' {
        $json = @{ is_error = $false; result = "Something else happened`n" } | ConvertTo-Json -Compress
        $r = ConvertFrom-ClaudeUsageOutput $json $script:now
        $r.Ok | Should -BeFalse
        $r.ErrorCode | Should -Be 'unexpected-output'
        $r.ErrorText | Should -Be '使用率を取得できません: Something else happened'
    }
    It '未ログインのときの費用表示(実出力)は、サブスクリプションで未ログインと判定する' {
        $text = "Total cost:            `$0.0000`nTotal duration (API):  0s`nTotal duration (wall): 5s`nUsage:                 0 input, 0 output"
        $r = ConvertFrom-ClaudeUsageOutput (@{ is_error = $false; result = $text } | ConvertTo-Json -Compress) $script:now
        $r.Ok | Should -BeFalse
        $r.ErrorCode | Should -Be 'no-subscription-login'
        $r.ErrorText | Should -Match '/login'
    }
    It 'is_error なら使用率行があっても失敗扱い' {
        $json = @{ is_error = $true; result = 'Current session: 10% used' } | ConvertTo-Json -Compress
        (ConvertFrom-ClaudeUsageOutput $json $script:now).Ok | Should -BeFalse
    }
    It 'JSON でなければ解釈できないエラー' {
        $r = ConvertFrom-ClaudeUsageOutput 'boom' $script:now
        $r.Ok | Should -BeFalse
        $r.ErrorText | Should -Match '解釈できません'
    }
    It '長いエラー文は切り詰める' {
        $json = @{ is_error = $false; result = ('x' * 200) } | ConvertTo-Json -Compress
        (ConvertFrom-ClaudeUsageOutput $json $script:now).ErrorText.Length | Should -BeLessOrEqual 80
    }
}

Describe 'New-ClaudeUsageStartInfo' {
    It 'モデルを呼ばない /usage を、セッションも MCP も残さずに実行する' {
        $psi = New-ClaudeUsageStartInfo 'C:\bin\claude.exe' 'C:\u\.claude-profiles\client' 'C:\tmp'
        $psi.FileName | Should -Be 'C:\bin\claude.exe'
        @($psi.ArgumentList) | Should -Be @('-p', '/usage', '--output-format', 'json', '--no-session-persistence', '--strict-mcp-config')
        $psi.Environment['CLAUDE_CONFIG_DIR'] | Should -Be 'C:\u\.claude-profiles\client'
        $psi.CreateNoWindow | Should -BeTrue
        $psi.RedirectStandardInput | Should -BeTrue
        $psi.WorkingDirectory | Should -Be 'C:\tmp'
    }
    It 'configDir が null なら親プロセス由来の CLAUDE_CONFIG_DIR を外す' {
        $backup = $env:CLAUDE_CONFIG_DIR
        try {
            $env:CLAUDE_CONFIG_DIR = 'C:\somewhere'
            $psi = New-ClaudeUsageStartInfo 'claude.exe' $null 'C:\tmp'
            $psi.Environment.ContainsKey('CLAUDE_CONFIG_DIR') | Should -BeFalse
        } finally {
            $env:CLAUDE_CONFIG_DIR = $backup
        }
    }
}

Describe 'Get-DefaultClaudeProfiles' {
    It 'ProfilesRoot が無ければ既定の 1 件(ConfigDir なし)' {
        $p = @(Get-DefaultClaudeProfiles (Join-Path $TestDrive 'none'))
        $p.Count | Should -Be 1
        $p[0].Name | Should -BeNullOrEmpty
        $p[0].ConfigDir | Should -BeNullOrEmpty
    }
    It '.credentials.json を持つディレクトリを名前順に列挙し、中身は読まない' {
        $root = Join-Path $TestDrive 'profiles'
        foreach ($n in 'company', 'client', 'empty') { New-Item -ItemType Directory -Path (Join-Path $root $n) -Force | Out-Null }
        # 中身が JSON でなくても検出される = ファイルを開いていない
        Set-Content (Join-Path $root 'company\.credentials.json') 'not json'
        Set-Content (Join-Path $root 'client\.credentials.json') 'not json'
        $p = @(Get-DefaultClaudeProfiles $root)
        $p.Name | Should -Be @('client', 'company')
        $p[0].ConfigDir | Should -Be (Join-Path $root 'client')
        $p[0].Provider | Should -Be 'claude'
    }
}

Describe 'Get-CodexProfile' {
    It 'auth.json があれば codex プロファイルを返す(中身は読まない)' {
        $home1 = Join-Path $TestDrive 'codex1'
        New-Item -ItemType Directory -Path $home1 -Force | Out-Null
        Set-Content (Join-Path $home1 'auth.json') 'not json'
        $p = @(Get-CodexProfile $home1)
        $p.Count | Should -Be 1
        $p[0].Provider | Should -Be 'codex'
    }
    It 'auth.json が無ければ空' {
        @(Get-CodexProfile (Join-Path $TestDrive 'codex-none')).Count | Should -Be 0
    }
}

Describe 'ConvertTo-UsageModelFromCodex' {
    It 'primary/secondary を FiveHour/SevenDay にマップする' {
        $raw = [pscustomobject]@{ rateLimits = [pscustomobject]@{
                primary   = [pscustomobject]@{ usedPercent = 12; resetsAt = 1789000000 }
                secondary = [pscustomobject]@{ usedPercent = 71; resetsAt = $null }
            } }
        $model = ConvertTo-UsageModelFromCodex $raw
        $model.FiveHour.Utilization | Should -Be 12
        $model.FiveHour.ResetsAt | Should -Be ([DateTimeOffset]::FromUnixTimeSeconds(1789000000))
        $model.SevenDay.Utilization | Should -Be 71
        $model.SevenDay.ResetsAt | Should -BeNullOrEmpty
        @($model.Others).Count | Should -Be 0
    }
}

Describe 'Format-TooltipPercent' {
    BeforeAll { $script:fs = [string][char]0x2007 }
    It '3 桁に満たない%は figure space で右に寄せる' {
        Format-TooltipPercent 6.0 | Should -Be ($script:fs * 2 + '6%')
        Format-TooltipPercent 63.0 | Should -Be ($script:fs + '63%')
        Format-TooltipPercent 100.0 | Should -Be '100%'
    }
    It '小数は丸める' {
        Format-TooltipPercent 12.4 | Should -Be ($script:fs + '12%')
    }
}

Describe 'Get-TooltipPrefix' {
    It 'アカウント名を 1 行目に単独で出す' {
        Get-TooltipPrefix 'company' | Should -Be "[company]`n"
    }
    It '名前が無ければ何も付けない' {
        Get-TooltipPrefix $null | Should -Be ''
    }
}

Describe 'Get-TooltipText / Get-TooltipBody' {
    BeforeAll {
        $script:fs = [string][char]0x2007
        $script:noon = [DateTimeOffset]::new([datetime]::Today.AddHours(12))
        $script:model = [pscustomobject]@{
            FiveHour = [pscustomobject]@{ Utilization = 10.0; ResetsAt = $script:noon.AddHours(2) }
            SevenDay = [pscustomobject]@{ Utilization = 90.0; ResetsAt = $script:noon.AddHours(3) }
        }
    }
    It '1 枠 1 行で、枠の名前の後ろをタブで区切る' {
        Get-TooltipText $script:model $script:noon $null |
            Should -Be "5時間`t$($script:fs)10% → 14:00`n週間`t$($script:fs)90% → 15:00"
    }
    It 'リセット時刻が無ければ%だけ出す' {
        $m = [pscustomobject]@{ FiveHour = [pscustomobject]@{ Utilization = 0.0; ResetsAt = $null }; SevenDay = $null }
        Get-TooltipText $m $script:noon $null | Should -Be "5時間`t$($script:fs * 2)0%`n週間`t?"
    }
    It 'モデル別の週間枠はモデル名の行で続けて出す' {
        $m = [pscustomobject]@{
            FiveHour = $script:model.FiveHour
            SevenDay = $script:model.SevenDay
            Others   = @([pscustomobject]@{ Label = '週間 (Fable)'; Utilization = 100.0; ResetsAt = $script:noon.AddHours(3) })
        }
        Get-TooltipText $m $script:noon $null |
            Should -Be "5時間`t$($script:fs)10% → 14:00`n週間`t$($script:fs)90% → 15:00`nFable`t100% → 15:00"
    }
    It 'stale 時は最終行に時点を付け、リセット時刻を過ぎた枠は リセット済' {
        $m = [pscustomobject]@{
            FiveHour = [pscustomobject]@{ Utilization = 55.0; ResetsAt = $script:noon.AddMinutes(-10) }
            SevenDay = [pscustomobject]@{ Utilization = 90.0; ResetsAt = $script:noon.AddHours(2) }
        }
        $stale = $script:noon.AddHours(-1)
        Get-TooltipText $m $script:noon $stale |
            Should -Be ("5時間`tリセット済`n週間`t$($script:fs)90% → 14:00`n(" + $stale.ToLocalTime().ToString('HH:mm') + '時点)')
    }
    It 'モデルが無くエラーがあればエラー文だけ' {
        Get-TooltipBody @{ Model = $null; LastSuccess = $null; IsStale = $true; ErrorText = 'err' } $script:noon | Should -Be 'err'
    }
    It '前回値があればエラー時も数字を残し、エラー文は最終行に出す' {
        $last = $script:noon.AddHours(-1)
        $state = @{ Model = $script:model; LastSuccess = $last; IsStale = $true; ErrorText = 'e' }
        Get-TooltipBody $state $script:noon |
            Should -Be ("5時間`t$($script:fs)10% → 14:00`n週間`t$($script:fs)90% → 15:00`n(" + $last.ToLocalTime().ToString('HH:mm') + "時点)`n※e")
    }
    It 'アカウント名・3 枠・時点・エラー文を合わせても 127 文字に収まる' {
        $m = [pscustomobject]@{
            FiveHour = $script:model.FiveHour
            SevenDay = [pscustomobject]@{ Utilization = 90.0; ResetsAt = $script:noon.AddDays(3) }
            Others   = @([pscustomobject]@{ Label = '週間 (Fable)'; Utilization = 100.0; ResetsAt = $script:noon.AddDays(3) })
        }
        $state = @{ Model = $m; LastSuccess = $script:noon.AddHours(-1); IsStale = $true; ErrorText = '使用率を取得できません: Not logged in' }
        ((Get-TooltipPrefix 'company') + (Get-TooltipBody $state $script:noon)).Length | Should -BeLessOrEqual 127
    }
}

Describe 'Get-DetailLines' {
    It '5時間枠・週間枠に続けてモデル別の枠を出す' {
        $noon = [DateTimeOffset]::new([datetime]::Today.AddHours(12))
        $model = [pscustomobject]@{
            FiveHour = [pscustomobject]@{ Utilization = 42.0; ResetsAt = $noon.AddHours(2) }
            SevenDay = $null
            Others   = @([pscustomobject]@{ Label = '週間 (Fable)'; Utilization = 15.0; ResetsAt = $noon.AddHours(-1) })
        }
        Get-DetailLines $model $noon | Should -Be @('5時間枠: 42%（リセット 14:00）', '週間枠: —', '週間 (Fable): 15%（リセット済）')
    }
    It 'モデル null でも 2 行出す' {
        @(Get-DetailLines $null ([DateTimeOffset]::UtcNow)).Count | Should -Be 2
    }
}

Describe 'Get-ThresholdNotifications' {
    BeforeAll {
        function New-Model($h, $d) {
            [pscustomobject]@{
                FiveHour = [pscustomobject]@{ Utilization = $h }
                SevenDay = [pscustomobject]@{ Utilization = $d }
            }
        }
    }
    It '閾値を跨いだら 1 回だけ通知する' {
        $r1 = Get-ThresholdNotifications (New-Model 81 10) @{} @(80, 95)
        @($r1.Messages).Count | Should -Be 1
        $r2 = Get-ThresholdNotifications (New-Model 82 10) $r1.State @(80, 95)
        @($r2.Messages).Count | Should -Be 0
    }
    It 'リセットで使用率が下がると再武装される' {
        $r1 = Get-ThresholdNotifications (New-Model 81 10) @{} @(80)
        $r2 = Get-ThresholdNotifications (New-Model 5 10) $r1.State @(80)
        $r3 = Get-ThresholdNotifications (New-Model 81 10) $r2.State @(80)
        @($r3.Messages).Count | Should -Be 1
    }
    It 'providerLabel が本文に入る' {
        (Get-ThresholdNotifications (New-Model 10 96) @{} @(95) 'Codex').Messages[0] | Should -Match '^Codex 週間枠'
    }
    It 'モデル別の週間枠も閾値ごとに 1 回だけ通知する' {
        $m = New-Model 10 50
        $m | Add-Member -NotePropertyName Others -NotePropertyValue @([pscustomobject]@{ Label = '週間 (Fable)'; Utilization = 100.0 })
        $r1 = Get-ThresholdNotifications $m @{} @(80, 95)
        @($r1.Messages).Count | Should -Be 2
        $r1.Messages[1] | Should -Be 'Claude 週間 (Fable)が 95% を超えました（現在 100%）'
        @((Get-ThresholdNotifications $m $r1.State @(80, 95)).Messages).Count | Should -Be 0
    }
}

Describe 'Update-UsageState' {
    It '成功なら最新値にし、失敗なら前回値を残してエラー文を立てる' {
        $state = (New-ProfileContext ([pscustomobject]@{ Name = 'company' })).State
        $m = [pscustomobject]@{ FiveHour = $null; SevenDay = $null; Others = @() }
        $t = [DateTimeOffset]::UtcNow
        Update-UsageState $state @{ Ok = $true; Model = $m } $t | Should -BeTrue
        $state.IsStale | Should -BeFalse
        $state.LastSuccess | Should -Be $t
        Update-UsageState $state @{ Ok = $false; ErrorText = 'x' } $t.AddMinutes(10) | Should -BeFalse
        $state.IsStale | Should -BeTrue
        $state.Model | Should -Be $m
        $state.LastSuccess | Should -Be $t
        $state.ErrorText | Should -Be 'x'
    }
}

Describe '使用状況キャッシュ' {
    BeforeAll {
        $script:saved = [DateTimeOffset]::FromUnixTimeMilliseconds(1789000000000)
        $script:cacheModel = [pscustomobject]@{
            FiveHour = [pscustomobject]@{ Utilization = 55.5; ResetsAt = [DateTimeOffset]::FromUnixTimeMilliseconds(1789003600000) }
            SevenDay = [pscustomobject]@{ Utilization = 90.0; ResetsAt = $null }
            Others   = @([pscustomobject]@{ Label = '週間 (Fable)'; Utilization = 15.0; ResetsAt = $null })
        }
    }
    It 'JSON を往復してもモデルと保存時刻が保たれる' {
        $back = ConvertFrom-UsageCacheJson (ConvertTo-UsageCacheJson $script:cacheModel $script:saved)
        $back.SavedAt | Should -Be $script:saved
        $back.Model.FiveHour.Utilization | Should -Be 55.5
        $back.Model.FiveHour.ResetsAt | Should -Be $script:cacheModel.FiveHour.ResetsAt
        $back.Model.SevenDay.ResetsAt | Should -BeNullOrEmpty
        @($back.Model.Others).Count | Should -Be 1
        $back.Model.Others[0].Label | Should -Be '週間 (Fable)'
    }
    It 'Others が空でも往復できる' {
        $m = [pscustomobject]@{ FiveHour = $null; SevenDay = $null; Others = @() }
        @((ConvertFrom-UsageCacheJson (ConvertTo-UsageCacheJson $m $script:saved)).Model.Others).Count | Should -Be 0
    }
    It '壊れた JSON や空文字なら null' {
        ConvertFrom-UsageCacheJson '{{{' | Should -BeNullOrEmpty
        ConvertFrom-UsageCacheJson '' | Should -BeNullOrEmpty
        ConvertFrom-UsageCacheJson '{"Foo":1}' | Should -BeNullOrEmpty
    }
    It 'ファイルに保存して読み戻せる(ディレクトリが無ければ作る)' {
        $path = Join-Path $TestDrive 'cache\company.json'
        Save-UsageCache $path $script:cacheModel $script:saved
        (Read-UsageCache $path).Model.SevenDay.Utilization | Should -Be 90.0
        Test-Path "$path.tmp" | Should -BeFalse
    }
    It 'キャッシュパスはプロファイル名、名前なしなら default' {
        Get-UsageCachePath 'C:\c' 'client' | Should -Be 'C:\c\claude-client.json'
        Get-UsageCachePath 'C:\c' $null | Should -Be 'C:\c\claude-default.json'
    }
    It 'Codex は codex.json。codex という名前の Claude アカウントとはファイルが分かれる' {
        Get-UsageCachePath 'C:\c' 'codex' 'codex' | Should -Be 'C:\c\codex.json'
        Get-UsageCachePath 'C:\c' 'codex' 'claude' | Should -Be 'C:\c\claude-codex.json'
    }
}

Describe 'Get-UniqueProfileLabels' {
    BeforeAll {
        function New-Defs([string[]]$claudeNames, [bool]$withCodex = $false) {
            $defs = @($claudeNames | ForEach-Object { [pscustomobject]@{ Name = $_; Provider = 'claude' } })
            if ($withCodex) { $defs += [pscustomobject]@{ Name = 'codex'; Provider = 'codex' } }
            $defs
        }
    }
    It '重複が無ければ先頭 2 文字のまま' {
        @(Get-UniqueProfileLabels (New-Defs @('client', 'company') $true)) | Should -Be @('CL', 'CO', 'CX')
    }
    It '先頭 2 文字が同じものは、先頭 1 文字 + 連番に変える' {
        @(Get-UniqueProfileLabels (New-Defs @('personal', 'work', 'work2', 'workshop'))) | Should -Be @('PE', 'W1', 'W2', 'W3')
    }
    It 'Codex と重なったときは Codex の CX を残し、Claude 側を変える' {
        @(Get-UniqueProfileLabels (New-Defs @('cx-team') $true)) | Should -Be @('C1', 'CX')
    }
    It '連番が既存のラベルや他の組の連番とぶつからない' {
        # c1 は元から C1。client / claude-main は CL が重複するので連番になるが、C1 は使えない
        @(Get-UniqueProfileLabels (New-Defs @('c1', 'claude-main', 'client'))) | Should -Be @('C1', 'C2', 'C3')
    }
    It '名前なし(アカウント 1 つ)はラベルなしのまま' {
        $labels = @(Get-UniqueProfileLabels @([pscustomobject]@{ Name = $null; Provider = 'claude' }, [pscustomobject]@{ Name = 'codex'; Provider = 'codex' }))
        $labels.Count | Should -Be 2
        $labels[0] | Should -BeNullOrEmpty
        $labels[1] | Should -Be 'CX'
    }
    It 'Get-TrayProfiles が重複を避けたラベルを付け、New-ProfileContext がそれを使う' {
        $p = @(Get-TrayProfiles @('work=D:\a,work2=D:\b') $true 'C:\Users\me')
        $p.Label | Should -Be @('W1', 'W2')
        (New-ProfileContext $p[1]).Label | Should -Be 'W2'
    }
}

Describe 'Get-ProfileLabel / New-ProfileContext' {
    It 'Claude は先頭 2 文字を大文字、Codex は CX、名前なしは null' {
        Get-ProfileLabel 'client' 'claude' | Should -Be 'CL'
        Get-ProfileLabel 'anything' 'codex' | Should -Be 'CX'
        Get-ProfileLabel $null 'claude' | Should -BeNullOrEmpty
        Get-ProfileLabel 'a' 'claude' | Should -Be 'A'
    }
    It 'Provider 未指定なら claude、ConfigDir を引き継ぐ' {
        $ctx = New-ProfileContext ([pscustomobject]@{ Name = 'company'; ConfigDir = 'C:\x' })
        $ctx.Provider | Should -Be 'claude'
        $ctx.ConfigDir | Should -Be 'C:\x'
        $ctx.State.Fetching | Should -BeFalse
    }
}

Describe 'New-UsageIcon / Add-UsageBarSegment' {
    It '各種の組み合わせで Icon を生成・破棄できる' {
        foreach ($case in @(
                @(62, $false, $null, $null, $null),
                @($null, $true, $null, $null, $null),
                @(100, $false, $null, $null, $null),
                @(71, $false, 'CL', 12, 71),
                @($null, $true, 'CX', $null, $null),
                @(46, $true, 'CO', 46, $null))) {
            $bundle = New-UsageIcon $case[0] $case[1] $case[2] $case[3] $case[4]
            $bundle.Icon | Should -BeOfType [System.Drawing.Icon]
            { Remove-UsageIcon $bundle } | Should -Not -Throw
        }
        { Remove-UsageIcon $null } | Should -Not -Throw
    }
    It 'モデル別の枠があれば 3 本目のバーを描く' {
        $with = New-UsageIcon 100 $false 'CO' 8 56 100 $true
        $without = New-UsageIcon 56 $false 'CO' 8 56 $null $false
        try {
            # 3 本目(y=13.5〜15.5)の右端: 100% なら赤で塗られる
            $px = $with.Bitmap.GetPixel(13, 14)
            $px.R | Should -BeGreaterThan 150
            $px.G | Should -BeLessThan 80
            # 2 本のときは同じ位置に赤は無い
            $without.Bitmap.GetPixel(13, 14).R | Should -BeLessThan 150
        } finally {
            Remove-UsageIcon $with
            Remove-UsageIcon $without
        }
    }
    It 'stale でも前回値があればグレーで描く' {
        $bmp = [System.Drawing.Bitmap]::new(16, 16)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try {
            Add-UsageBarSegment $g 9.5 100 $true
            $px = $bmp.GetPixel(8, 10)
            ($px.R -eq $px.G -and $px.G -eq $px.B) | Should -BeTrue
            $px.R | Should -BeGreaterThan 90
        } finally {
            $g.Dispose(); $bmp.Dispose()
        }
    }
}
