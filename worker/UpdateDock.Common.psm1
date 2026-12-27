#Requires -Version 5.1
<#
.SYNOPSIS
    Shared UpdateDock helpers: paths, winget discovery, policy, state I/O, process detection.
.NOTES
    Designed for Windows PowerShell 5.1 and PowerShell 7. SYSTEM-safe.
#>

Set-StrictMode -Version Latest

$script:UpdateDockRoot     = 'C:\ProgramData\UpdateDock'
$script:UpdateDockLogs     = 'C:\ProgramData\UpdateDock\logs'
$script:UpdateDockSignals  = 'C:\ProgramData\UpdateDock\signals'
$script:UpdateDockState    = 'C:\ProgramData\UpdateDock\state.json'
$script:UpdateDockConfig   = 'C:\ProgramData\UpdateDock\config.json'
$script:UpdateDockSignal   = 'C:\ProgramData\UpdateDock\signals\user-actions.json'

# Known package -> process names. Never used to kill; only to defer.
$script:ProcessMap = @{
    'Google.Chrome'                       = @('chrome')
    'Google.Chrome.EXE'                   = @('chrome')
    'Mozilla.Firefox'                     = @('firefox')
    'Microsoft.Edge'                      = @('msedge')
    'Microsoft.VisualStudioCode'          = @('Code')
    'Microsoft.VisualStudioCode.Insiders' = @('Code - Insiders')
    'VideoLAN.VLC'                        = @('vlc')
    'Notepad++.Notepad++'                 = @('notepad++')
    '7zip.7zip'                           = @('7zFM', '7zG')
    'Adobe.Acrobat.Reader.64-bit'         = @('AcroRd32', 'Acrobat')
    'Adobe.Acrobat.Reader.32-bit'         = @('AcroRd32', 'Acrobat')
    'Git.Git'                             = @('git-bash', 'git-gui')
    'SlackTechnologies.Slack'             = @('slack')
    'Zoom.Zoom'                           = @('Zoom')
    'Microsoft.Teams'                     = @('ms-teams', 'Teams')
    'Spotify.Spotify'                     = @('Spotify')
    'Discord.Discord'                     = @('Discord')
    'Notion.Notion'                       = @('Notion')
}

function Get-UpdateDockPaths {
    [CmdletBinding()]
    param(
        [string]$Root
    )
    if (-not $Root) {
        if ($env:UPDATEDOCK_DATA) { $Root = $env:UPDATEDOCK_DATA }
        else { $Root = $script:UpdateDockRoot }
    }
    [pscustomobject]@{
        Root    = $Root
        Logs    = Join-Path $Root 'logs'
        Signals = Join-Path $Root 'signals'
        State   = Join-Path $Root 'state.json'
        Config  = Join-Path $Root 'config.json'
        Signal  = Join-Path (Join-Path $Root 'signals') 'user-actions.json'
    }
}

function Initialize-UpdateDockDirectories {
    [CmdletBinding()]
    param([string]$Root)
    $p = Get-UpdateDockPaths -Root $Root
    foreach ($dir in @($p.Root, $p.Logs, $p.Signals, (Join-Path $p.Root 'mods'), (Join-Path $p.Root 'list-cache'))) {
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }
    return $p
}

function Get-UpdateDockDesktopAppInstallerInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FolderName)
    if ($FolderName -match '^Microsoft\.DesktopAppInstaller_([0-9]+(?:\.[0-9]+){1,3})_(x64|arm64|x86|neutral)_') {
        try {
            return [pscustomobject]@{
                Name    = $FolderName
                Version = [version]$Matches[1]
                Arch    = $Matches[2]
            }
        } catch {
            return $null
        }
    }
    return $null
}

function Get-UpdateDockPreferredArchitecture {
    [CmdletBinding()]
    param([string]$Architecture)
    $raw = $Architecture
    if (-not $raw) { $raw = $env:PROCESSOR_ARCHITECTURE }
    if (-not $raw) { $raw = $env:PROCESSOR_ARCHITEW6432 }
    switch -Regex ([string]$raw) {
        'ARM64' { return 'arm64' }
        'AMD64|X64|x86_64' { return 'x64' }
        'X86' { return 'x86' }
        default { return 'x64' }
    }
}

function Select-UpdateDockWingetCandidate {
    [CmdletBinding()]
    param(
        [array]$Candidates,
        [string]$Architecture
    )
    $want = Get-UpdateDockPreferredArchitecture -Architecture $Architecture
    $parsed = @()
    foreach ($c in @($Candidates)) {
        if (-not $c) { continue }
        $info = $null
        if ($c.Name) { $info = Get-UpdateDockDesktopAppInstallerInfo -FolderName ([string]$c.Name) }
        if (-not $info -and $c.Version -and $c.Arch) {
            try {
                $info = [pscustomobject]@{ Name = [string]$c.Name; Version = [version]$c.Version; Arch = [string]$c.Arch }
            } catch { $info = $null }
        }
        if (-not $info) { continue }
        $parsed += [pscustomobject]@{
            Name    = $info.Name
            Version = $info.Version
            Arch    = $info.Arch
            Path    = $c.Path
        }
    }
    $matched = @($parsed | Where-Object { $_.Arch -eq $want } | Sort-Object Version -Descending)
    if ($matched.Count -gt 0) { return $matched[0] }
    $neutral = @($parsed | Where-Object { $_.Arch -eq 'neutral' } | Sort-Object Version -Descending)
    if ($neutral.Count -gt 0) { return $neutral[0] }
    $any = @($parsed | Sort-Object Version -Descending)
    if ($any.Count -gt 0) { return $any[0] }
    return $null
}

function Test-UpdateDockRunningAsSystem {
    [CmdletBinding()]
    param()
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        if ($identity -and $identity.User -and $identity.User.Value -eq 'S-1-5-18') { return $true }
    } catch {}
    if ($env:USERNAME -eq 'SYSTEM') { return $true }
    return $false
}

function Get-UpdateDockWindowsAppsRoots {
    [CmdletBinding()]
    param()
    $roots = @()
    $bases = @()
    if (${env:ProgramFiles}) { $bases += ${env:ProgramFiles} }
    if (${env:ProgramW6432}) { $bases += ${env:ProgramW6432} }
    if (${env:ProgramFiles(x86)}) { $bases += ${env:ProgramFiles(x86)} }
    if ($env:OS -eq 'Windows_NT') {
        $bases += @('C:\Program Files', 'C:\Program Files (x86)')
    }
    foreach ($base in $bases) {
        if (-not $base) { continue }
        try {
            $windowsApps = Join-Path $base 'WindowsApps' -ErrorAction Stop
        } catch {
            continue
        }
        if ($roots -notcontains $windowsApps) { $roots += $windowsApps }
    }
    return $roots
}

function Get-UpdateDockDesktopAppInstallerFolders {
    [CmdletBinding()]
    param()
    $folders = @()
    foreach ($windowsApps in @(Get-UpdateDockWindowsAppsRoots)) {
        if (-not $windowsApps) { continue }
        if (-not (Test-Path -LiteralPath $windowsApps -ErrorAction SilentlyContinue)) { continue }
        try {
            $packages = @(Get-ChildItem -LiteralPath $windowsApps -Directory -Filter 'Microsoft.DesktopAppInstaller_*' -Force -ErrorAction SilentlyContinue)
        } catch {
            $packages = @()
        }
        foreach ($pkg in $packages) {
            if ($pkg) { $folders += $pkg }
        }
    }
    return $folders
}

function Add-UpdateDockWingetPathCandidate {
    param(
        [array]$List,
        [string]$Name,
        [string]$Path
    )
    $out = @()
    foreach ($existing in @($List)) {
        if ($existing) { $out += $existing }
        if ($existing -and $existing.Path -eq $Path) { return $out }
    }
    if ($Path) {
        $out += [pscustomobject]@{ Name = $Name; Path = $Path }
    }
    return $out
}

function Test-UpdateDockWingetBinary {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WingetPath)
    if (-not (Test-Path -LiteralPath $WingetPath -ErrorAction SilentlyContinue)) { return $false }
    try {
        $run = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList @('--version') -TimeoutSec 20
        if ($run.TimedOut) { return $false }
        if ($run.ExitCode -ne 0 -and -not $run.Output) { return $false }
        return [bool]($run.Output -match 'v?\d+\.\d+')
    } catch {
        return $false
    }
}

function Find-UpdateDockWinget {
    <#
    .SYNOPSIS
        Locate winget.exe in SYSTEM context via DesktopAppInstaller package path.
        SYSTEM cannot rely on the user WindowsApps execution alias.
        Picks the newest semantic version for the current architecture (x64/arm64/neutral)
        and verifies the binary with --version.
    #>
    [CmdletBinding()]
    param()

    $candidates = @()
    foreach ($pkg in @(Get-UpdateDockDesktopAppInstallerFolders)) {
        if (-not $pkg) { continue }
        $exe = Join-Path $pkg.FullName 'winget.exe'
        $candidates = @(Add-UpdateDockWingetPathCandidate -List $candidates -Name $pkg.Name -Path $exe)
    }

    $ordered = @()
    $preferred = Select-UpdateDockWingetCandidate -Candidates $candidates
    if ($preferred) { $ordered += $preferred }
    foreach ($c in @($candidates)) {
        if ($preferred -and $c.Path -eq $preferred.Path) { continue }
        $info = $null
        if ($c.Name) { $info = Get-UpdateDockDesktopAppInstallerInfo -FolderName $c.Name }
        if ($info) {
            $ordered += [pscustomobject]@{ Name = $c.Name; Path = $c.Path; Version = $info.Version; Arch = $info.Arch }
        } else {
            $ordered += $c
        }
    }
    $ordered = @($ordered | Sort-Object { if ($_.Version) { $_.Version } else { [version]'0.0' } } -Descending)
    if ($preferred) {
        $rest = @($ordered | Where-Object { $_.Path -ne $preferred.Path })
        $ordered = @($preferred) + $rest
    }
    foreach ($item in $ordered) {
        if ($item.Path -and (Test-UpdateDockWingetBinary -WingetPath $item.Path)) {
            return $item.Path
        }
    }

    foreach ($appxQuery in @(
        { Get-AppxPackage -AllUsers -Name 'Microsoft.DesktopAppInstaller' -ErrorAction Stop },
        { Get-AppxPackage -Name 'Microsoft.DesktopAppInstaller' -ErrorAction Stop }
    )) {
        try {
            $appxList = @(& $appxQuery | Sort-Object Version -Descending)
            foreach ($appx in $appxList) {
                if (-not $appx -or -not $appx.InstallLocation) { continue }
                $exe = Join-Path $appx.InstallLocation 'winget.exe'
                if (Test-UpdateDockWingetBinary -WingetPath $exe) { return $exe }
            }
        } catch {
            # SYSTEM may lack Appx cmdlets in constrained sessions; path scan above is primary.
        }
    }

    try {
        $provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop |
            Where-Object { $_ -and $_.DisplayName -eq 'Microsoft.DesktopAppInstaller' })
        foreach ($pkg in $provisioned) {
            if (-not $pkg -or -not $pkg.InstallLocation) { continue }
            $exe = Join-Path $pkg.InstallLocation 'winget.exe'
            if (Test-UpdateDockWingetBinary -WingetPath $exe) { return $exe }
        }
    } catch {}

    if (-not (Test-UpdateDockRunningAsSystem)) {
        if ($env:LOCALAPPDATA) {
            $alias = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
            if (Test-UpdateDockWingetBinary -WingetPath $alias) { return $alias }
        }
        $cmd = Get-Command 'winget.exe' -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source -and (Test-UpdateDockWingetBinary -WingetPath $cmd.Source)) {
            return $cmd.Source
        }
        if ($env:PATH) {
            foreach ($dir in @($env:PATH -split ';')) {
                if (-not $dir) { continue }
                try {
                    $exe = Join-Path $dir.Trim() 'winget.exe' -ErrorAction Stop
                    if (Test-UpdateDockWingetBinary -WingetPath $exe) { return $exe }
                } catch {}
            }
        }
    } else {
        $cmd = Get-Command 'winget.exe' -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source -and (Test-UpdateDockWingetBinary -WingetPath $cmd.Source)) {
            return $cmd.Source
        }
    }

    return $null
}

function Read-UpdateDockJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return $raw | ConvertFrom-Json
}

function Write-UpdateDockAtomicJson {
    <#
    .SYNOPSIS
        Write JSON via temp file + replace so readers never observe a partial document.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Object
    )
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $json = $Object | ConvertTo-Json -Depth 12
    $tmp = "$Path.$PID.$([guid]::NewGuid().ToString('n')).tmp"
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($tmp, $json, $utf8)
    $attempt = 0
    $wrote = $false
    while (-not $wrote -and $attempt -lt 6) {
        $attempt++
        try {
            if (Test-Path -LiteralPath $Path) {
                $bak = "$Path.$PID.bak"
                [System.IO.File]::Replace($tmp, $Path, $bak, $true)
                if (Test-Path -LiteralPath $bak) {
                    Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
                }
            } else {
                Move-Item -LiteralPath $tmp -Destination $Path -Force
            }
            $wrote = $true
        } catch {
            Start-Sleep -Milliseconds (40 * $attempt)
        }
    }
    if (-not $wrote) {
        throw "Could not write $Path"
    }
    if (Test-Path -LiteralPath $tmp) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

function Get-UpdateDockDefaultConfig {
    [CmdletBinding()]
    param()
    $here = $PSScriptRoot
    $bundled = Join-Path $here 'config.json'
    if (Test-Path -LiteralPath $bundled) {
        return Read-UpdateDockJson -Path $bundled
    }
    return [pscustomobject]@{
        schemaVersion = 1
        branding = [pscustomobject]@{
            appName = 'UpdateDock'; orgName = ''; orgBadge = ''; accentColor = '#0067C0'
        }
        schedule = [pscustomobject]@{
            intervalHours = 24; runAtStartup = $true
            quietHours = [pscustomobject]@{ enabled = $true; start = '08:00'; end = '18:00' }
        }
        policy = [pscustomobject]@{
            mode = 'blocklist'; allowlist = @(); blocklist = @('Microsoft.WindowsStore')
            autoUpdate = $true; deferralMinutes = 60; maxDeferralCount = 3; hiddenDeferral = $true; killRunningApps = $false
            installTimeoutMinutes = 15; batterySkipBelow = 20; circuitBreakerFailures = 3; circuitBreakerHours = 24
        }
        ui = [pscustomobject]@{ language = 'en'; theme = 'system' }
        settings = [pscustomobject]@{
            appsSchedule = 'Automatic'; checkFrequency = 'Daily'; quietHours = '08:00-18:00'
            restartMode = 'Tonight'; deferUpdates = 'Off'; appEngine = 'Auto'; autoStart = $true
            includeStoreOffice = 'On'; driversFirmware = 'Automatic'
            updateStore = $true; updateOffice = $true; updateDrivers = $true
        }
    }
}

function Get-UpdateDockConfig {
    [CmdletBinding()]
    param([string]$Root)
    $p = Get-UpdateDockPaths -Root $Root
    $cfg = $null
    if (Test-Path -LiteralPath $p.Config) {
        $cfg = Read-UpdateDockJson -Path $p.Config
    }
    if (-not $cfg) { $cfg = Get-UpdateDockDefaultConfig }
    # Harden: never allow process kill regardless of config tampering.
    if ($cfg.policy) {
        $cfg.policy | Add-Member -NotePropertyName killRunningApps -NotePropertyValue $false -Force
        $hiddenProp = $cfg.policy.PSObject.Properties['hiddenDeferral']
        if (-not $hiddenProp -or $null -eq $hiddenProp.Value) {
            $cfg.policy | Add-Member -NotePropertyName hiddenDeferral -NotePropertyValue $true -Force
        }
        $policyDefaults = @{
            installTimeoutMinutes  = 15
            batterySkipBelow       = 20
            circuitBreakerFailures = 3
            circuitBreakerHours    = 24
        }
        foreach ($key in $policyDefaults.Keys) {
            $prop = $cfg.policy.PSObject.Properties[$key]
            if (-not $prop -or $null -eq $prop.Value) {
                $cfg.policy | Add-Member -NotePropertyName $key -NotePropertyValue $policyDefaults[$key] -Force
            }
        }
        $cfg.policy.allowlist = @(Protect-UpdateDockPolicyList -List $cfg.policy.allowlist)
        $cfg.policy.blocklist = @(Protect-UpdateDockPolicyList -List $cfg.policy.blocklist)
    }
    if ($cfg.PSObject.Properties['centralConfigUrl'] -and $cfg.centralConfigUrl) {
        if (-not (Test-UpdateDockHttpsUrl -Url ([string]$cfg.centralConfigUrl))) {
            $cfg | Add-Member -NotePropertyName centralConfigUrl -NotePropertyValue $null -Force
        }
    }
    if (-not $cfg.settings) {
        $cfg | Add-Member -NotePropertyName settings -NotePropertyValue ([pscustomobject]@{}) -Force
    }
    $defaults = @{
        appsSchedule = 'Automatic'; checkFrequency = 'Daily'; quietHours = '08:00-18:00'
        restartMode = 'Tonight'; deferUpdates = 'Off'; appEngine = 'Auto'; autoStart = $true
        includeStoreOffice = 'On'; driversFirmware = 'Automatic'
        updateStore = $true; updateOffice = $true; updateDrivers = $true
    }
    foreach ($key in $defaults.Keys) {
        $prop = $cfg.settings.PSObject.Properties[$key]
        if (-not $prop -or $null -eq $prop.Value) {
            $cfg.settings | Add-Member -NotePropertyName $key -NotePropertyValue $defaults[$key] -Force
        }
    }
    if ($cfg.settings.includeStoreOffice -eq 'Off') {
        $cfg.settings | Add-Member -NotePropertyName updateStore -NotePropertyValue $false -Force
        $cfg.settings | Add-Member -NotePropertyName updateOffice -NotePropertyValue $false -Force
    }
    if ($cfg.settings.driversFirmware -eq 'Off') {
        $cfg.settings | Add-Member -NotePropertyName updateDrivers -NotePropertyValue $false -Force
    }
    $cfg = Merge-UpdateDockUserSettings -Config $cfg -Root $Root
    return $cfg
}

function Get-UpdateDockUserSettingsPath {
    [CmdletBinding()]
    param([string]$Root)
    $p = Get-UpdateDockPaths -Root $Root
    return (Join-Path $p.Signals 'user-settings.json')
}

function Merge-UpdateDockUserSettings {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config,
        [string]$Root,
        $Settings
    )
    if (-not $Settings) {
        $path = Get-UpdateDockUserSettingsPath -Root $Root
        if (Test-Path -LiteralPath $path) {
            try { $Settings = Read-UpdateDockJson -Path $path } catch { $Settings = $null }
        }
    }
    if (-not $Settings) { return $Config }
    if ($Settings.PSObject.Properties['settings'] -and $Settings.settings) { $Settings = $Settings.settings }
    if (-not $Config.settings) {
        $Config | Add-Member -NotePropertyName settings -NotePropertyValue ([pscustomobject]@{}) -Force
    }
    foreach ($prop in @($Settings.PSObject.Properties)) {
        if ($null -eq $prop.Value) { continue }
        $Config.settings | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value -Force
    }
    if ($Config.settings.includeStoreOffice -eq 'Off') {
        $Config.settings | Add-Member -NotePropertyName updateStore -NotePropertyValue $false -Force
        $Config.settings | Add-Member -NotePropertyName updateOffice -NotePropertyValue $false -Force
    }
    if ($Config.settings.driversFirmware -eq 'Off') {
        $Config.settings | Add-Member -NotePropertyName updateDrivers -NotePropertyValue $false -Force
    }
    if (-not $Config.schedule) {
        $Config | Add-Member -NotePropertyName schedule -NotePropertyValue ([pscustomobject]@{}) -Force
    }
    $freq = [string]$Config.settings.checkFrequency
    if ($freq -eq 'Weekly' -or $freq -eq 'Manual') {
        $Config.schedule | Add-Member -NotePropertyName intervalHours -NotePropertyValue 168 -Force
    } elseif ($freq -eq 'Daily') {
        $Config.schedule | Add-Member -NotePropertyName intervalHours -NotePropertyValue 24 -Force
    }
    $quiet = [string]$Config.settings.quietHours
    if (-not $Config.schedule.quietHours) {
        $Config.schedule | Add-Member -NotePropertyName quietHours -NotePropertyValue ([pscustomobject]@{ enabled = $true; start = '08:00'; end = '18:00' }) -Force
    }
    if ($quiet -eq '07:00-22:00') {
        $Config.schedule.quietHours.enabled = $true
        $Config.schedule.quietHours.start = '07:00'
        $Config.schedule.quietHours.end = '22:00'
    } elseif ($quiet -eq 'AlwaysAsk') {
        $Config.schedule.quietHours.enabled = $false
    } elseif ($quiet -eq '08:00-18:00') {
        $Config.schedule.quietHours.enabled = $true
        $Config.schedule.quietHours.start = '08:00'
        $Config.schedule.quietHours.end = '18:00'
    }
    return $Config
}

function Save-UpdateDockMergedConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config,
        [string]$Root
    )
    $p = Get-UpdateDockPaths -Root $Root
    Write-UpdateDockAtomicJson -Path $p.Config -Object $Config
}

function Test-UpdateDockPackageAllowed {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [Parameter(Mandatory)]$Policy
    )
    $id = $PackageId.Trim()
    if (-not (Test-UpdateDockPackageId -PackageId $id)) { return $false }
    $mode = [string]$Policy.mode
    if ($mode -eq 'allowlist') {
        $list = @(Protect-UpdateDockPolicyList -List $Policy.allowlist)
        $hits = @($list | Where-Object { $_ -and ($id -eq $_ -or $id -like $_) })
        return $hits.Count -gt 0
    }
    $block = @(Protect-UpdateDockPolicyList -List $Policy.blocklist)
    foreach ($b in $block) {
        if (-not $b) { continue }
        if ($id -eq $b -or $id -like $b) { return $false }
    }
    return $true
}

function Get-UpdateDockProcessNames {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string]$PackageName
    )
    if ($script:ProcessMap.ContainsKey($PackageId)) {
        return @($script:ProcessMap[$PackageId])
    }
    if ($PackageName) {
        $guess = ($PackageName -replace '[^A-Za-z0-9]', '')
        if ($guess) { return @($guess) }
    }
    return @()
}

function Test-UpdateDockAppRunning {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string]$PackageName
    )
    $names = Get-UpdateDockProcessNames -PackageId $PackageId -PackageName $PackageName
    foreach ($n in $names) {
        $procs = @(Get-Process -Name $n -ErrorAction SilentlyContinue)
        if ($procs.Count -gt 0) { return $true }
    }
    return $false
}

function Get-UpdateDockVisibleWaiting {
    [CmdletBinding()]
    param([array]$Waiting)
    return @($Waiting | Where-Object { -not $_.hidden })
}

function Get-UpdateDockOverallStatus {
    [CmdletBinding()]
    param(
        [array]$Queue,
        [array]$Waiting,
        [array]$History,
        [string]$Phase
    )
    if ($Phase -eq 'checking') { return 'checking' }
    $q = @($Queue)
    if ($q | Where-Object { $_.status -in @('downloading', 'installing', 'queued', 'completed') }) {
        return 'updating'
    }
    # Failures and hidden deferrals stay off the user-facing status.
    return 'up_to_date'
}

function Test-UpdateDockWauPresent {
    [CmdletBinding()]
    param()
    $roots = @()
    if ($env:OS -eq 'Windows_NT') {
        $roots = @(
            'C:\Program Files\Winget-AutoUpdate',
            'C:\ProgramData\Winget-AutoUpdate'
        )
    }
    if ($env:UPDATEDOCK_WAU_ROOT) { $roots = @($env:UPDATEDOCK_WAU_ROOT) + $roots }
    foreach ($root in $roots) {
        if (-not $root) { continue }
        try {
            if (Test-Path -LiteralPath (Join-Path $root 'Winget-Upgrade.ps1') -ErrorAction SilentlyContinue) { return $true }
            if (Test-Path -LiteralPath (Join-Path $root 'logs\updates.log') -ErrorAction SilentlyContinue) { return $true }
            if (Test-Path -LiteralPath (Join-Path $root 'excluded_apps.txt') -ErrorAction SilentlyContinue) { return $true }
        } catch {
            continue
        }
    }
    try {
        if (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Policies\Romanitho\Winget-AutoUpdate') { return $true }
        if (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate') { return $true }
    } catch {}
    return $false
}

function Get-UpdateDockUserFacingStatus {
    [CmdletBinding()]
    param([string]$Status)
    if ($Status -in @('updating', 'checking')) { return $Status }
    return 'up_to_date'
}

function New-UpdateDockState {
    [CmdletBinding()]
    param(
        [string]$OverallStatus = 'up_to_date',
        [string]$WingetPath,
        $PolicySnapshot,
        [array]$Queue = @(),
        [array]$Waiting = @(),
        [array]$History = @(),
        [string]$LastCheckAt,
        [string]$LastSuccessAt,
        [string]$CheckPhase,
        [string]$CheckStatusText
    )
    $now = [datetime]::UtcNow.ToString('o')
    $q = @($Queue)
    $w = @($Waiting)
    $h = @($History)
    [pscustomobject]@{
        schemaVersion  = 1
        generatedAt    = $now
        machine        = $env:COMPUTERNAME
        overallStatus  = $OverallStatus
        lastCheckAt    = $(if ($LastCheckAt) { $LastCheckAt } else { $now })
        lastSuccessAt  = $LastSuccessAt
        wingetPath     = $WingetPath
        policySnapshot = $PolicySnapshot
        checkPhase     = $(if ($CheckPhase) { $CheckPhase } else { $null })
        checkStatusText = $(if ($CheckStatusText) { $CheckStatusText } else { $null })
        queue          = $q
        waiting        = $w
        history        = $h
        summary        = [pscustomobject]@{
            pending  = @($q | Where-Object { $_.status -eq 'queued' }).Count
            updating = @($q | Where-Object { $_.status -in @('downloading', 'installing') }).Count
            waiting  = $w.Count
            updated  = @($h | Where-Object { $_.result -eq 'updated' }).Count
            failed   = @($h | Where-Object { $_.result -eq 'failed' }).Count
        }
    }
}

function Set-UpdateDockCheckStatus {
    [CmdletBinding()]
    param(
        [string]$Root,
        [Parameter(Mandatory)][string]$Phase,
        [Parameter(Mandatory)][string]$Text,
        [string]$WingetPath,
        $PolicySnapshot,
        [array]$History = @(),
        [array]$Waiting = @()
    )
    $p = Get-UpdateDockPaths -Root $Root
    $state = New-UpdateDockState -OverallStatus 'checking' -WingetPath $WingetPath -PolicySnapshot $PolicySnapshot -History $History -Waiting $Waiting -CheckPhase $Phase -CheckStatusText $Text
    Write-UpdateDockAtomicJson -Path $p.State -Object $state
}

function Write-UpdateDockLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LogsDir,
        [Parameter(Mandatory)][string]$PackageId,
        [Parameter(Mandatory)][string]$Content
    )
    $safe = Get-UpdateDockSafeFileToken -Value $PackageId
    $path = Join-Path $LogsDir "$safe.log"
    if (-not (Test-UpdateDockPathInside -Parent $LogsDir -Child $path)) {
        $safe = 'package'
        $path = Join-Path $LogsDir "$safe.log"
    }
    $utf8 = New-Object System.Text.UTF8Encoding $false
    $text = [string]$Content
    $maxBytes = 1048576
    if ($text.Length -gt $maxBytes) {
        $text = $text.Substring($text.Length - $maxBytes)
    }
    [System.IO.File]::WriteAllText($path, $text, $utf8)
    return "$safe.log"
}

# Parser, discovery, and upgrade helpers are defined in UpdateDock.Hardening.ps1.

function Get-UpdateDockSettingFlag {
    [CmdletBinding()]
    param(
        $Settings,
        [Parameter(Mandatory)][string]$Name,
        [bool]$Default = $true
    )
    if (-not $Settings) { return $Default }
    $prop = $Settings.PSObject.Properties[$Name]
    if (-not $prop -or $null -eq $prop.Value) { return $Default }
    if ($prop.Value -is [bool]) { return [bool]$prop.Value }
    $text = [string]$prop.Value
    if ($text -in @('0', 'Off', 'off', 'false', 'False')) { return $false }
    if ($text -in @('1', 'On', 'on', 'Automatic', 'true', 'True')) { return $true }
    return $Default
}

function Get-UpdateDockDeviceVendor {
    [CmdletBinding()]
    param([string]$Manufacturer)
    $name = [string]$Manufacturer
    if ([string]::IsNullOrWhiteSpace($name)) {
        try {
            $sys = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
            if ($sys -and $sys.Manufacturer) { $name = [string]$sys.Manufacturer }
        } catch {
            $name = ''
        }
    }
    if ([string]::IsNullOrWhiteSpace($name)) { return 'none' }
    if ($name -match 'VMware|VirtualBox|QEMU|Xen|innotek|Parallels|Hyper-V|Bochs') { return 'none' }
    if ($name -match 'Dell') { return 'dell' }
    if ($name -match 'Lenovo') { return 'lenovo' }
    if ($name -match 'HP|Hewlett-Packard|Hewlett Packard') { return 'hp' }
    return 'none'
}

function ConvertTo-UpdateDockDeviceName {
    [CmdletBinding()]
    param([string]$RawName)
    $text = [string]$RawName
    if ([string]::IsNullOrWhiteSpace($text)) { return 'Device update' }
    if ($text -match '(?i)dock') { return 'Dock firmware' }
    if ($text -match '(?i)wi-?fi|wlan|wireless|wifi') { return 'Wi-Fi driver' }
    if ($text -match '(?i)bluetooth') { return 'Bluetooth driver' }
    if ($text -match '(?i)bios|uefi|firmware') { return 'System firmware' }
    if ($text -match '(?i)audio|sound|realtek') { return 'Audio driver' }
    if ($text -match '(?i)video|graphics|display|nvidia|radeon|intel graphics') { return 'Graphics driver' }
    if ($text -match '(?i)chipset') { return 'Chipset driver' }
    if ($text -match '(?i)ethernet|network|\blan\b') { return 'Network driver' }
    if ($text -match '(?i)thunderbolt|usb4') { return 'Thunderbolt driver' }
    if ($text -match '(?i)camera|webcam') { return 'Camera driver' }
    return 'Device update'
}

function Get-UpdateDockOfficeClientPath {
    [CmdletBinding()]
    param()
    $roots = @()
    if (${env:ProgramFiles}) { $roots += ${env:ProgramFiles} }
    if (${env:ProgramFiles(x86)}) { $roots += ${env:ProgramFiles(x86)} }
    if ($env:OS -eq 'Windows_NT') {
        $roots += @('C:\Program Files', 'C:\Program Files (x86)')
    }
    foreach ($root in $roots) {
        try {
            $exe = Join-Path $root 'Common Files\microsoft shared\ClickToRun\OfficeC2RClient.exe' -ErrorAction Stop
            if (Test-Path -LiteralPath $exe -ErrorAction SilentlyContinue) { return $exe }
        } catch {
            continue
        }
    }
    return $null
}

function Test-UpdateDockOfficeRunning {
    [CmdletBinding()]
    param()
    $names = @('WINWORD', 'EXCEL', 'POWERPNT', 'OUTLOOK', 'ONENOTE', 'MSACCESS', 'MSPUB', 'VISIO', 'WINPROJ')
    foreach ($n in $names) {
        $procs = @(Get-Process -Name $n -ErrorAction SilentlyContinue)
        if ($procs.Count -gt 0) { return $true }
    }
    return $false
}

function Get-UpdateDockOfficeUpdateArgs {
    [CmdletBinding()]
    param()
    return @('/update', 'user', 'displaylevel=false', 'forceappshutdown=false')
}

function Find-UpdateDockDellCommandUpdate {
    [CmdletBinding()]
    param()
    $candidates = @()
    if ($env:OS -eq 'Windows_NT') {
        $candidates = @(
            'C:\Program Files\Dell\CommandUpdate\dcu-cli.exe',
            'C:\Program Files (x86)\Dell\CommandUpdate\dcu-cli.exe'
        )
    }
    foreach ($path in $candidates) {
        try {
            if (Test-Path -LiteralPath $path -ErrorAction SilentlyContinue) { return $path }
        } catch {
            continue
        }
    }
    return $null
}

function Find-UpdateDockHpImageAssistant {
    [CmdletBinding()]
    param()
    $candidates = @()
    if ($env:OS -eq 'Windows_NT') {
        $candidates = @(
            'C:\Program Files\HP\HP Image Assistant\HPImageAssistant.exe',
            'C:\Program Files (x86)\HP\HP Image Assistant\HPImageAssistant.exe',
            'C:\Program Files\HP\HPIA\HPImageAssistant.exe'
        )
    }
    foreach ($path in $candidates) {
        try {
            if (Test-Path -LiteralPath $path -ErrorAction SilentlyContinue) { return $path }
        } catch {
            continue
        }
    }
    return $null
}

function Test-UpdateDockLenovoUpdateModule {
    [CmdletBinding()]
    param()
    try {
        $mod = Get-Module -ListAvailable -Name 'LSUClient' -ErrorAction SilentlyContinue
        return [bool]$mod
    } catch {
        return $false
    }
}

# Discovery and upgrade entry points are defined in UpdateDock.Hardening.ps1.

function Read-UpdateDockSignals {
    [CmdletBinding()]
    param([string]$Root)
    $p = Get-UpdateDockPaths -Root $Root
    if (-not (Test-Path -LiteralPath $p.Signal)) { return @() }
    try {
        $doc = Read-UpdateDockJson -Path $p.Signal
        if ($doc -and $doc.actions) { return @($doc.actions) }
    } catch {
        return @()
    }
    return @()
}

function Clear-UpdateDockSignals {
    [CmdletBinding()]
    param([string]$Root)
    $p = Get-UpdateDockPaths -Root $Root
    if (Test-Path -LiteralPath $p.Signal) {
        Remove-Item -LiteralPath $p.Signal -Force -ErrorAction SilentlyContinue
    }
}

function Merge-UpdateDockWaitingDeferrals {
    [CmdletBinding()]
    param(
        [array]$Waiting,
        [array]$PreviousWaiting
    )
    $prev = @{}
    foreach ($w in @($PreviousWaiting)) {
        if ($w.packageId) { $prev[$w.packageId] = $w }
    }
    $out = @()
    foreach ($w in @($Waiting)) {
        if ($prev.ContainsKey($w.packageId)) {
            $old = $prev[$w.packageId]
            if (-not $w.deferUntil -and $old.deferUntil) { $w.deferUntil = $old.deferUntil }
            if ($null -eq $w.deferCount -and $null -ne $old.deferCount) { $w.deferCount = $old.deferCount }
            if ($null -eq $w.updateWhenClosed -and $null -ne $old.updateWhenClosed) { $w.updateWhenClosed = $old.updateWhenClosed }
            if ($null -eq $w.hidden -and $null -ne $old.hidden) { $w.hidden = $old.hidden }
        }
        $out += $w
    }
    return $out
}

$hardeningPath = Join-Path $PSScriptRoot 'UpdateDock.Hardening.ps1'
. $hardeningPath

Export-ModuleMember -Function @(
    'Get-UpdateDockPaths',
    'Initialize-UpdateDockDirectories',
    'Find-UpdateDockWinget',
    'Repair-UpdateDockWinget',
    'Test-UpdateDockWingetRepairDue',
    'Set-UpdateDockWingetRepairStamp',
    'Get-UpdateDockDesktopAppInstallerFolders',
    'Test-UpdateDockRunningAsSystem',
    'Get-UpdateDockDesktopAppInstallerInfo',
    'Get-UpdateDockPreferredArchitecture',
    'Select-UpdateDockWingetCandidate',
    'Test-UpdateDockWingetBinary',
    'Read-UpdateDockJson',
    'Write-UpdateDockAtomicJson',
    'Get-UpdateDockDefaultConfig',
    'Get-UpdateDockConfig',
    'Get-UpdateDockUserSettingsPath',
    'Merge-UpdateDockUserSettings',
    'Save-UpdateDockMergedConfig',
    'Test-UpdateDockPackageAllowed',
    'Get-UpdateDockProcessNames',
    'Test-UpdateDockAppRunning',
    'Get-UpdateDockVisibleWaiting',
    'Get-UpdateDockOverallStatus',
    'Get-UpdateDockUserFacingStatus',
    'Test-UpdateDockWauPresent',
    'New-UpdateDockState',
    'Set-UpdateDockCheckStatus',
    'Write-UpdateDockLog',
    'ConvertTo-UpdateDockWingetText',
    'ConvertFrom-UpdateDockWingetTable',
    'Get-UpdateDockAvailableUpgrades',
    'Test-UpdateDockWingetUnsupportedArgument',
    'Test-UpdateDockWingetScopeDenied',
    'Invoke-UpdateDockWingetUpgrade',
    'Invoke-UpdateDockRetryableAction',
    'Get-UpdateDockSettingFlag',
    'Get-UpdateDockDeviceVendor',
    'ConvertTo-UpdateDockDeviceName',
    'Get-UpdateDockOfficeClientPath',
    'Test-UpdateDockOfficeRunning',
    'Get-UpdateDockOfficeUpdateArgs',
    'Find-UpdateDockDellCommandUpdate',
    'Find-UpdateDockHpImageAssistant',
    'Test-UpdateDockLenovoUpdateModule',
    'Read-UpdateDockSignals',
    'Clear-UpdateDockSignals',
    'Merge-UpdateDockWaitingDeferrals',
    'Test-UpdateDockPackageId',
    'Test-UpdateDockPolicyToken',
    'Protect-UpdateDockPolicyList',
    'Test-UpdateDockHttpsUrl',
    'Get-UpdateDockSafeFileToken',
    'Test-UpdateDockPathInside',
    'ConvertTo-UpdateDockSignedExitCode',
    'Get-UpdateDockExitClass',
    'Test-UpdateDockWingetSourceError',
    'Update-UpdateDockWingetSources',
    'Set-UpdateDockUtf8Encoding',
    'Get-UpdateDockWinGetClientUpgrades',
    'ConvertFrom-UpdateDockWingetJson',
    'Invoke-UpdateDockProcess',
    'Stop-UpdateDockProcessTree',
    'Enter-UpdateDockWorkerMutex',
    'Exit-UpdateDockWorkerMutex',
    'Get-UpdateDockPreflight',
    'Test-UpdateDockMeteredNetwork',
    'Get-UpdateDockBatteryStatus',
    'Invoke-UpdateDockLogHygiene',
    'Get-UpdateDockCircuitPath',
    'Test-UpdateDockCircuitOpen',
    'Register-UpdateDockPackageResult',
    'Invoke-UpdateDockModHook',
    'Get-UpdateDockPackageScope',
    'Set-UpdateDockRestartTonight',
    'Get-UpdateDockRemoteListIds',
    'Sync-UpdateDockListPath',
    'Get-UpdateDockCentralConfig',
    'Start-UpdateDockUserWorker',
    'Merge-UpdateDockUserScopeState'
)
