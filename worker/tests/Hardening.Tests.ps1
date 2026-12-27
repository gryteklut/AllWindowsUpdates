#Requires -Version 5.1
BeforeAll {
    $script:Module = Join-Path (Split-Path $PSScriptRoot -Parent) 'UpdateDock.Common.psm1'
    Import-Module $script:Module -Force
    $script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("updatedock-hard-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Path $script:TempRoot -Force | Out-Null
}

AfterAll {
    if (Test-Path $script:TempRoot) {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Semantic winget resolution' {
    It 'parses DesktopAppInstaller folder versions and architectures' {
        $info = Get-UpdateDockDesktopAppInstallerInfo -FolderName 'Microsoft.DesktopAppInstaller_1.22.11261.0_x64__8wekyb3d8bbwe'
        $info.Version | Should -Be ([version]'1.22.11261.0')
        $info.Arch | Should -Be 'x64'
        $arm = Get-UpdateDockDesktopAppInstallerInfo -FolderName 'Microsoft.DesktopAppInstaller_1.21.0.0_arm64__8wekyb3d8bbwe'
        $arm.Arch | Should -Be 'arm64'
        $neutral = Get-UpdateDockDesktopAppInstallerInfo -FolderName 'Microsoft.DesktopAppInstaller_1.20.0.0_neutral__8wekyb3d8bbwe'
        $neutral.Arch | Should -Be 'neutral'
    }

    It 'sorts versions semantically rather than as strings' {
        $candidates = @(
            [pscustomobject]@{ Name = 'Microsoft.DesktopAppInstaller_1.9.0.0_x64__8wekyb3d8bbwe'; Path = 'nine' }
            [pscustomobject]@{ Name = 'Microsoft.DesktopAppInstaller_1.10.0.0_x64__8wekyb3d8bbwe'; Path = 'ten' }
            [pscustomobject]@{ Name = 'Microsoft.DesktopAppInstaller_1.22.0.0_arm64__8wekyb3d8bbwe'; Path = 'arm' }
        )
        $x64 = Select-UpdateDockWingetCandidate -Candidates $candidates -Architecture 'AMD64'
        $x64.Path | Should -Be 'ten'
        $x64.Version | Should -Be ([version]'1.10.0.0')
        $arm = Select-UpdateDockWingetCandidate -Candidates $candidates -Architecture 'ARM64'
        $arm.Path | Should -Be 'arm'
    }

    It 'falls back to a neutral DesktopAppInstaller package' {
        $candidates = @(
            [pscustomobject]@{ Name = 'Microsoft.DesktopAppInstaller_1.22.0.0_neutral__8wekyb3d8bbwe'; Path = 'neutral' }
        )
        $picked = Select-UpdateDockWingetCandidate -Candidates $candidates -Architecture 'AMD64'
        $picked.Path | Should -Be 'neutral'
        $picked.Arch | Should -Be 'neutral'
    }
}

Describe 'Localized and truncated winget tables' {
    It 'parses a Norwegian header and skips truncated IDs and spinner lines' {
        $text = @"
   -
   \
Navn                 ID                           Versjon      Tilgjengelig Kilde
---------------------------------------------------------------------------------
Mozilla Firefox      Mozilla.Firefox              133.0        134.0        winget
Long App             Publisher.VeryLongPackageI…  1.0          2.0          winget
Unknown Tool         Contoso.Unknown              Unknown      3.1          winget
2 oppgraderinger tilgjengelig.
"@
        $rows = @(ConvertFrom-UpdateDockWingetTable -Text $text)
        $rows.Count | Should -Be 2
        $rows[0].Id | Should -Be 'Mozilla.Firefox'
        $rows[1].Id | Should -Be 'Contoso.Unknown'
        $rows[1].Version | Should -Be 'Unknown'
    }

    It 'parses a German header' {
        $text = @"
Name                 ID                           Version      Verfügbar    Quelle
---------------------------------------------------------------------------------
Google Chrome        Google.Chrome                131.0        132.0        winget
1 Aktualisierungen verfügbar.
"@
        $rows = @(ConvertFrom-UpdateDockWingetTable -Text $text)
        $rows.Count | Should -Be 1
        $rows[0].Id | Should -Be 'Google.Chrome'
        $rows[0].AvailableVersion | Should -Be '132.0'
    }

    It 'returns no rows for empty winget output' {
        @(ConvertFrom-UpdateDockWingetTable -Text '').Count | Should -Be 0
        @(ConvertFrom-UpdateDockWingetTable -Text $null).Count | Should -Be 0
        @(ConvertFrom-UpdateDockWingetJson -Text '').Count | Should -Be 0
    }

    It 'parses live Windows winget upgrade output with CR spinner frames' {
        $fixture = Join-Path $PSScriptRoot 'fixtures\winget-upgrade-windows.txt'
        $text = [System.IO.File]::ReadAllText($fixture)
        $text | Should -Match ([char]13)
        $rows = @(ConvertFrom-UpdateDockWingetTable -Text $text)
        $rows.Count | Should -BeGreaterThan 0
        $ids = @($rows | ForEach-Object { $_.Id })
        $ids | Should -Contain 'Git.Git'
        ($rows | Where-Object { $_.Id -eq 'Git.Git' }).AvailableVersion | Should -Not -BeNullOrEmpty
    }
}

Describe 'Exit-code engine' {
    It 'classifies success, reboot, retry, and skip codes' {
        Get-UpdateDockExitClass -ExitCode 0 | Should -Be 'success'
        Get-UpdateDockExitClass -ExitCode 3010 | Should -Be 'reboot'
        Get-UpdateDockExitClass -ExitCode 1641 | Should -Be 'reboot'
        Get-UpdateDockExitClass -ExitCode 1618 | Should -Be 'retry'
        Get-UpdateDockExitClass -ExitCode -1978335189 | Should -Be 'skipped'
        Get-UpdateDockExitClass -ExitCode -1978335212 | Should -Be 'skipped'
        Get-UpdateDockExitClass -ExitCode 2316632107 | Should -Be 'skipped'
        Get-UpdateDockExitClass -ExitCode 1603 | Should -Be 'failed'
    }

    It 'maps reboot-required upgrades onto Restart tonight' {
        $root = Join-Path $script:TempRoot 'reboot'
        $null = Initialize-UpdateDockDirectories -Root $root
        Set-UpdateDockRestartTonight -Root $root
        $state = Read-UpdateDockJson -Path (Join-Path $root 'windows-state.json')
        $state.status | Should -Be 'restart_tonight'
        $state.restartPending | Should -BeTrue
    }
}

Describe 'Circuit breaker' {
    It 'opens a 24 hour cooldown after three consecutive failures' {
        $root = Join-Path $script:TempRoot 'breaker'
        $null = Initialize-UpdateDockDirectories -Root $root
        Test-UpdateDockCircuitOpen -Root $root -PackageId 'Mozilla.Firefox' | Should -BeFalse
        Register-UpdateDockPackageResult -Root $root -PackageId 'Mozilla.Firefox' -Class 'failed' -ExitCode 1603
        Register-UpdateDockPackageResult -Root $root -PackageId 'Mozilla.Firefox' -Class 'failed' -ExitCode 1603
        Test-UpdateDockCircuitOpen -Root $root -PackageId 'Mozilla.Firefox' | Should -BeFalse
        Register-UpdateDockPackageResult -Root $root -PackageId 'Mozilla.Firefox' -Class 'failed' -ExitCode 1603
        Test-UpdateDockCircuitOpen -Root $root -PackageId 'Mozilla.Firefox' | Should -BeTrue
        $doc = Read-UpdateDockJson -Path (Join-Path $root 'circuit-breaker.json')
        $until = [datetime]$doc.'Mozilla.Firefox'.until
        ($until.ToUniversalTime() - [datetime]::UtcNow).TotalHours | Should -BeGreaterThan 23
        Register-UpdateDockPackageResult -Root $root -PackageId 'Mozilla.Firefox' -Class 'success' -ExitCode 0
        Test-UpdateDockCircuitOpen -Root $root -PackageId 'Mozilla.Firefox' | Should -BeFalse
    }

    It 'holds skipped packages for 24 hours so they never retry-loop' {
        $root = Join-Path $script:TempRoot 'breaker-skip'
        $null = Initialize-UpdateDockDirectories -Root $root
        Register-UpdateDockPackageResult -Root $root -PackageId 'Contoso.Skip' -Class 'skipped' -ExitCode -1978335189
        Test-UpdateDockCircuitOpen -Root $root -PackageId 'Contoso.Skip' | Should -BeTrue
        $doc = Read-UpdateDockJson -Path (Join-Path $root 'circuit-breaker.json')
        $doc.'Contoso.Skip'.failures | Should -Be 0
        $doc.'Contoso.Skip'.skipped | Should -BeTrue
    }
}

Describe 'Hung installer watchdog' {
    It 'terminates a process that exceeds the timeout' {
        $sleep = '/bin/sleep'
        $sleepArgs = @('8')
        if (-not (Test-Path -LiteralPath $sleep)) {
            $gitSleep = 'C:\Program Files\Git\usr\bin\sleep.exe'
            if (Test-Path -LiteralPath $gitSleep) {
                $sleep = $gitSleep
            } elseif ($env:OS -eq 'Windows_NT') {
                $sleep = Join-Path $env:SystemRoot 'System32\ping.exe'
                $sleepArgs = @('-n', '8', '127.0.0.1')
            } else {
                $sleep = 'sleep'
            }
        }
        $result = Invoke-UpdateDockProcess -FilePath $sleep -ArgumentList $sleepArgs -TimeoutSec 1
        $result.TimedOut | Should -BeTrue
        $result.ExitCode | Should -Be 258
    }

    It 'returns the real exit code when the process finishes in time' {
        $pwshPath = (Get-Process -Id $PID).Path
        $result = Invoke-UpdateDockProcess -FilePath $pwshPath -ArgumentList @('-NoProfile', '-Command', 'exit 0') -TimeoutSec 15
        $result.TimedOut | Should -BeFalse
        $result.ExitCode | Should -Be 0
    }
}

Describe 'Package ID allowlist' {
    It 'accepts real winget IDs and rejects injection payloads' {
        Test-UpdateDockPackageId -PackageId 'Mozilla.Firefox' | Should -BeTrue
        Test-UpdateDockPackageId -PackageId 'Notepad++.Notepad++' | Should -BeTrue
        Test-UpdateDockPackageId -PackageId '7zip.7zip' | Should -BeTrue
        Test-UpdateDockPackageId -PackageId 'Mozilla.Firefox; calc' | Should -BeFalse
        Test-UpdateDockPackageId -PackageId 'foo/bar' | Should -BeFalse
        Test-UpdateDockPackageId -PackageId '..\Windows' | Should -BeFalse
        Test-UpdateDockPackageId -PackageId 'id with spaces' | Should -BeFalse
    }

    It 'drops unsafe tokens from policy lists and refuses them as packages' {
        $policy = [pscustomobject]@{
            mode = 'blocklist'
            allowlist = @()
            blocklist = @('Microsoft.WindowsStore', 'evil; calc', 'Mozilla.Firefox')
        }
        $loadedRoot = Join-Path $script:TempRoot 'policy'
        $paths = Initialize-UpdateDockDirectories -Root $loadedRoot
        $cfg = Get-UpdateDockDefaultConfig
        $cfg.policy.blocklist = @('Microsoft.WindowsStore', 'evil; calc')
        Write-UpdateDockAtomicJson -Path $paths.Config -Object $cfg
        $loaded = Get-UpdateDockConfig -Root $paths.Root
        $loaded.policy.blocklist | Should -Contain 'Microsoft.WindowsStore'
        $loaded.policy.blocklist | Should -Not -Contain 'evil; calc'
        Test-UpdateDockPackageAllowed -PackageId 'Mozilla.Firefox; calc' -Policy $policy | Should -BeFalse
        Test-UpdateDockPackageAllowed -PackageId 'Mozilla.Firefox' -Policy $policy | Should -BeFalse
    }

    It 'keeps log and mod paths inside their directories' {
        $logs = Join-Path $script:TempRoot 'logs-safe'
        New-Item -ItemType Directory -Path $logs -Force | Out-Null
        $name = Write-UpdateDockLog -LogsDir $logs -PackageId '..\..\Windows\evil' -Content 'nope'
        $name | Should -Not -Match '\.\.'
        Test-UpdateDockPathInside -Parent $logs -Child (Join-Path $logs $name) | Should -BeTrue
        Get-UpdateDockSafeFileToken -Value '..\..\secret' | Should -Not -Match '[\\/]'
    }
}

Describe 'HTTPS ListPath and offline cache' {
    It 'accepts only HTTPS URLs' {
        Test-UpdateDockHttpsUrl -Url 'https://example.invalid/lists' | Should -BeTrue
        Test-UpdateDockHttpsUrl -Url 'http://example.invalid/lists' | Should -BeFalse
        Test-UpdateDockHttpsUrl -Url 'file:///tmp/lists' | Should -BeFalse
    }

    It 'rejects HTTP and falls back to the local cache' {
        $cache = Join-Path $script:TempRoot 'excluded-cache.txt'
        Set-Content -LiteralPath $cache -Value "Mozilla.Firefox`nGoogle.Chrome & calc`nSlackTechnologies.Slack"
        $ids = @(Get-UpdateDockRemoteListIds -Url 'http://example.invalid/excluded_apps.txt' -CachePath $cache)
        $ids | Should -Contain 'Mozilla.Firefox'
        $ids | Should -Contain 'SlackTechnologies.Slack'
        $ids | Should -Not -Contain 'Google.Chrome & calc'
    }

    It 'uses the cache when an HTTPS fetch is offline' {
        $cache = Join-Path $script:TempRoot 'offline-cache.txt'
        Set-Content -LiteralPath $cache -Value "VideoLAN.VLC`n"
        $ids = @(Get-UpdateDockRemoteListIds -Url 'https://127.0.0.1:1/excluded_apps.txt' -CachePath $cache)
        $ids | Should -Contain 'VideoLAN.VLC'
    }
}

Describe 'Metered and battery preflight' {
    It 'skips downloads on a metered network unless Refresh is requested' {
        $held = Get-UpdateDockPreflight -Metered $true -BatteryPercent 90 -OnBattery $false
        $held.AllowDownloads | Should -BeFalse
        $held.AllowHeavy | Should -BeFalse
        $held.Reason | Should -Be 'metered'
        $forced = Get-UpdateDockPreflight -Force -Metered $true -BatteryPercent 90 -OnBattery $false
        $forced.AllowDownloads | Should -BeTrue
        $forced.AllowHeavy | Should -BeTrue
    }

    It 'skips heavy upgrades when the battery is below the threshold' {
        $low = Get-UpdateDockPreflight -Metered $false -BatteryPercent 15 -OnBattery $true -BatterySkipBelow 20
        $low.AllowDownloads | Should -BeTrue
        $low.AllowHeavy | Should -BeFalse
        $low.Reason | Should -Be 'battery'
        $ok = Get-UpdateDockPreflight -Metered $false -BatteryPercent 55 -OnBattery $true -BatterySkipBelow 20
        $ok.AllowHeavy | Should -BeTrue
    }
}

Describe 'Log rotation' {
    It 'prunes logs older than 30 days and trims oversized files' {
        $logs = Join-Path $script:TempRoot 'rotate'
        New-Item -ItemType Directory -Path $logs -Force | Out-Null
        $old = Join-Path $logs 'old.log'
        $big = Join-Path $logs 'big.log'
        $keep = Join-Path $logs 'keep.log'
        Set-Content -LiteralPath $old -Value 'stale'
        Set-Content -LiteralPath $keep -Value 'fresh'
        [System.IO.File]::WriteAllText($big, ('x' * 200))
        (Get-Item $old).LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-40)
        Invoke-UpdateDockLogHygiene -LogsDir $logs -MaxBytes 50 -KeepDays 30
        Test-Path -LiteralPath $old | Should -BeFalse
        Test-Path -LiteralPath $keep | Should -BeTrue
        (Get-Item $big).Length | Should -BeLessOrEqual 50
    }
}

Describe 'mods hooks' {
    It 'runs a preinstall hook and isolates a failing hook' {
        $mods = Join-Path $script:TempRoot 'mods'
        New-Item -ItemType Directory -Path $mods -Force | Out-Null
        $marker = Join-Path $script:TempRoot 'hook-ran.txt'
        $okHook = Join-Path $mods 'Mozilla.Firefox-preinstall.ps1'
        $badHook = Join-Path $mods 'Google.Chrome-preinstall.ps1'
        Set-Content -LiteralPath $okHook -Value "Set-Content -LiteralPath '$marker' -Value 'ran'"
        Set-Content -LiteralPath $badHook -Value 'throw "hook failed"'
        $ok = Invoke-UpdateDockModHook -PackageId 'Mozilla.Firefox' -Phase 'preinstall' -ModsDirs @($mods) -TimeoutSec 20
        $ok.Ran | Should -BeTrue
        $ok.Ok | Should -BeTrue
        Test-Path -LiteralPath $marker | Should -BeTrue
        $bad = Invoke-UpdateDockModHook -PackageId 'Google.Chrome' -Phase 'preinstall' -ModsDirs @($mods) -TimeoutSec 20
        $bad.Ran | Should -BeTrue
        $bad.Ok | Should -BeFalse
        $missing = Invoke-UpdateDockModHook -PackageId 'VideoLAN.VLC' -Phase 'installed' -ModsDirs @($mods)
        $missing.Ran | Should -BeFalse
        $missing.Ok | Should -BeTrue
        $evil = Invoke-UpdateDockModHook -PackageId '..\..\evil' -Phase 'preinstall' -ModsDirs @($mods)
        $evil.Ran | Should -BeFalse
    }
}

Describe 'Single-instance mutex' {
    It 'blocks a second process until the first releases the mutex' {
        $first = Enter-UpdateDockWorkerMutex
        $first.Owned | Should -BeTrue
        $probe = @'
Import-Module $env:UPDATEDOCK_TEST_MODULE -Force
$gate = Enter-UpdateDockWorkerMutex
Write-Output $gate.Owned
if ($gate.Owned) { Exit-UpdateDockWorkerMutex -Gate $gate }
'@
        $env:UPDATEDOCK_TEST_MODULE = $script:Module
        $pwshPath = (Get-Process -Id $PID).Path
        $out = & $pwshPath -NoProfile -Command $probe
        ($out | Select-Object -Last 1).ToString() | Should -Be 'False'
        Exit-UpdateDockWorkerMutex -Gate $first
        $again = Enter-UpdateDockWorkerMutex
        $again.Owned | Should -BeTrue
        Exit-UpdateDockWorkerMutex -Gate $again
    }
}

Describe 'User-scope classification' {
    It 'treats typical per-user apps as user scope' {
        Get-UpdateDockPackageScope -PackageId 'SlackTechnologies.Slack' | Should -Be 'user'
        Get-UpdateDockPackageScope -PackageId 'Spotify.Spotify' | Should -Be 'user'
        Get-UpdateDockPackageScope -PackageId 'Mozilla.Firefox' | Should -Be 'machine'
        Get-UpdateDockPackageScope -PackageId 'Mozilla.Firefox' -DiscoveredScope 'User' | Should -Be 'user'
    }
}

Describe '1618 retry' {
    It 'retries ERROR_INSTALL_ALREADY_RUNNING with backoff and then succeeds' {
        $script:retryAttempts = 0
        $result = Invoke-UpdateDockRetryableAction -MaxRetries 3 -RetryDelayMs 20 -Action {
            $script:retryAttempts++
            if ($script:retryAttempts -lt 2) {
                return [pscustomobject]@{ ExitCode = 1618; Output = 'busy'; TimedOut = $false }
            }
            return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false }
        }
        $result.ExitCode | Should -Be 0
        $script:retryAttempts | Should -Be 2
        Get-UpdateDockExitClass -ExitCode 1618 | Should -Be 'retry'
    }
}

Describe 'Source error detection' {
    It 'recognizes stale winget source failures' {
        Test-UpdateDockWingetSourceError -Text 'Failed when searching source: winget' -ExitCode 1 | Should -BeTrue
        Test-UpdateDockWingetSourceError -Text 'No applicable upgrade found' -ExitCode 0 | Should -BeFalse
        Test-UpdateDockWingetSourceError -Text "Failed to open the predefined source;`n0x80070005 : Access is denied." -ExitCode -2147024891 | Should -BeFalse
        Test-UpdateDockWingetScopeDenied -Text '0x80070005 : Access is denied.' -ExitCode -2147024891 | Should -BeTrue
        Test-UpdateDockWingetUnsupportedArgument -Text "Argument name was not recognized for the current command: '--output'" -ExitCode -1978335230 | Should -BeTrue
    }
}

Describe 'Worker mutex wrapper' {
    It 'writes a user-facing state after a dry run' {
        $root = Join-Path $script:TempRoot 'worker-run'
        & (Join-Path (Split-Path $PSScriptRoot -Parent) 'UpdateDock.Worker.ps1') -Root $root -DryRun
        $state = Get-Content (Join-Path $root 'state.json') -Raw | ConvertFrom-Json
        @('up_to_date', 'updating', 'checking') | Should -Contain $state.overallStatus
        if (@($state.queue).Count -gt 0) {
            $state.overallStatus | Should -Be 'updating'
        }
        & (Join-Path (Split-Path $PSScriptRoot -Parent) 'UpdateDock.UserWorker.ps1') -Root $root -DryRun
        Test-Path (Join-Path $root 'user-scope-state.json') | Should -BeTrue
    }
}

Describe 'Live winget discovery' {
    It 'finds the same upgrades that winget reports on this machine' {
        $winget = Find-UpdateDockWinget
        if (-not $winget) { return }
        $native = Invoke-UpdateDockProcess -FilePath $winget -ArgumentList @('upgrade', '--accept-source-agreements', '--disable-interactivity') -TimeoutSec 180
        $nativeRows = @(ConvertFrom-UpdateDockWingetTable -Text $native.Output)
        $found = @(Get-UpdateDockAvailableUpgrades -WingetPath $winget)
        if ($nativeRows.Count -eq 0) {
            $found.Count | Should -Be 0
            return
        }
        $found.Count | Should -BeGreaterThan 0
        $foundIds = @($found | ForEach-Object { $_.Id })
        foreach ($row in $nativeRows) {
            $foundIds | Should -Contain $row.Id
        }
    }
}
