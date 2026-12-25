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
    foreach ($dir in @($p.Root, $p.Logs, $p.Signals)) {
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }
    return $p
}

function Find-UpdateDockWinget {
    <#
    .SYNOPSIS
        Locate winget.exe in SYSTEM context via DesktopAppInstaller package path.
        SYSTEM cannot rely on the user WindowsApps execution alias.
    #>
    [CmdletBinding()]
    param()

    $programFiles = ${env:ProgramFiles}
    if (-not $programFiles -and $env:OS -eq 'Windows_NT') { $programFiles = 'C:\Program Files' }

    $windowsApps = $null
    if ($programFiles) {
        try { $windowsApps = Join-Path $programFiles 'WindowsApps' -ErrorAction Stop } catch { $windowsApps = $null }
    }
    if ($windowsApps -and (Test-Path -LiteralPath $windowsApps -ErrorAction SilentlyContinue)) {
        $pattern = Join-Path $windowsApps 'Microsoft.DesktopAppInstaller_*_*__8wekyb3d8bbwe'
        $packages = @(Get-Item -Path $pattern -ErrorAction SilentlyContinue)
        $packages = $packages | Sort-Object {
            if ($_.Name -match 'Microsoft\.DesktopAppInstaller_([0-9.]+)_') {
                try { [version]$Matches[1] } catch { [version]'0.0' }
            } else {
                [version]'0.0'
            }
        } -Descending

        foreach ($pkg in $packages) {
            $exe = Join-Path $pkg.FullName 'winget.exe'
            if (Test-Path -LiteralPath $exe) {
                return $exe
            }
        }
    }

    # Appx fallback (works when the current identity can enumerate packages)
    try {
        $appx = Get-AppxPackage -AllUsers -Name 'Microsoft.DesktopAppInstaller' -ErrorAction Stop |
            Sort-Object Version -Descending |
            Select-Object -First 1
        if ($appx -and $appx.InstallLocation) {
            $exe = Join-Path $appx.InstallLocation 'winget.exe'
            if (Test-Path -LiteralPath $exe) { return $exe }
        }
    } catch {
        # SYSTEM may lack Appx cmdlets in constrained sessions; path scan above is primary.
    }

    $cmd = Get-Command 'winget.exe' -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source)) {
        return $cmd.Source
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
    $tmp = "$Path.$PID.tmp"
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($tmp, $json, $utf8)
    if (Test-Path -LiteralPath $Path) {
        $bak = "$Path.bak"
        [System.IO.File]::Replace($tmp, $Path, $bak, $true)
        if (Test-Path -LiteralPath $bak) {
            Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
        }
    } else {
        Move-Item -LiteralPath $tmp -Destination $Path -Force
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
    return $cfg
}

function Test-UpdateDockPackageAllowed {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [Parameter(Mandatory)]$Policy
    )
    $id = $PackageId.Trim()
    $mode = [string]$Policy.mode
    if ($mode -eq 'allowlist') {
        $list = @($Policy.allowlist)
        $hits = @($list | Where-Object { $_ -and ($id -eq $_ -or $id -like $_) })
        return $hits.Count -gt 0
    }
    $block = @($Policy.blocklist)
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
        [string]$LastSuccessAt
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

function Write-UpdateDockLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LogsDir,
        [Parameter(Mandatory)][string]$PackageId,
        [Parameter(Mandatory)][string]$Content
    )
    $safe = ($PackageId -replace '[^A-Za-z0-9._-]', '_')
    $path = Join-Path $LogsDir "$safe.log"
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($path, $Content, $utf8)
    return "$safe.log"
}

function ConvertFrom-UpdateDockWingetTable {
    <#
    .SYNOPSIS
        Parse `winget upgrade` tabular output into objects.
    #>
    [CmdletBinding()]
    param([string]$Text)
    $results = @()
    if ([string]::IsNullOrWhiteSpace($Text)) { return $results }
    $lines = $Text -split "`r?`n"
    $headerIdx = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*Name\s+Id\s+Version\s+Available') {
            $headerIdx = $i
            break
        }
        # Localized headers still contain Id / Version tokens in many locales; fall back to dash separator.
        if ($lines[$i] -match '-{5,}' -and $i -gt 0) {
            $headerIdx = $i - 1
            break
        }
    }
    if ($headerIdx -lt 0) { return $results }
    $header = $lines[$headerIdx]
    $idStart = $header.IndexOf('Id')
    $verStart = $header.IndexOf('Version')
    $availStart = $header.IndexOf('Available')
    $srcStart = $header.IndexOf('Source')
    if ($idStart -lt 0 -or $verStart -lt 0 -or $availStart -lt 0) { return $results }

    for ($i = $headerIdx + 2; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -match 'upgrades? available' -or $line -match 'oppgraderinger') { continue }
        if ($line.Length -lt $availStart) { continue }
        $name = $line.Substring(0, [Math]::Min($idStart, $line.Length)).Trim()
        $id = ''
        $ver = ''
        $avail = ''
        if ($line.Length -gt $idStart) {
            $idLen = [Math]::Max(0, [Math]::Min($verStart, $line.Length) - $idStart)
            $id = $line.Substring($idStart, $idLen).Trim()
        }
        if ($line.Length -gt $verStart) {
            $verLen = [Math]::Max(0, [Math]::Min($availStart, $line.Length) - $verStart)
            $ver = $line.Substring($verStart, $verLen).Trim()
        }
        if ($line.Length -gt $availStart) {
            $end = if ($srcStart -gt $availStart -and $line.Length -gt $srcStart) { $srcStart } else { $line.Length }
            $avail = $line.Substring($availStart, [Math]::Max(0, $end - $availStart)).Trim()
        }
        if ($id -and $avail) {
            $results += [pscustomobject]@{
                Name             = $name
                Id               = $id
                Version          = $ver
                AvailableVersion = $avail
            }
        }
    }
    return $results
}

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

function Get-UpdateDockAvailableUpgrades {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WingetPath,
        [string]$Source
    )
    $jsonArgs = @('upgrade', '--output', 'json', '--accept-source-agreements', '--disable-interactivity')
    if ($Source) { $jsonArgs += @('--source', $Source) }
    $jsonOut = & $WingetPath @jsonArgs 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0 -and $jsonOut -match '^\s*[\{\[]') {
        try {
            $parsed = $jsonOut | ConvertFrom-Json
            $items = @()
            $source = $parsed
            if ($parsed.PSObject.Properties.Name -contains 'Sources') { $source = $parsed }
            # winget JSON shapes vary; collect objects that look like packages
            $candidates = @()
            if ($parsed -is [System.Array]) { $candidates = $parsed }
            elseif ($parsed.Packages) { $candidates = @($parsed.Packages) }
            elseif ($parsed.Upgrades) { $candidates = @($parsed.Upgrades) }
            foreach ($c in $candidates) {
                $id = $c.PackageIdentifier; if (-not $id) { $id = $c.Id }
                $name = $c.PackageName; if (-not $name) { $name = $c.Name }
                $ver = $c.InstalledVersion; if (-not $ver) { $ver = $c.Version }
                $avail = $c.AvailableVersion; if (-not $avail) { $avail = $c.Available }
                if ($id -and $avail) {
                    $items += [pscustomobject]@{
                        Name = $name; Id = $id; Version = $ver; AvailableVersion = $avail
                    }
                }
            }
            if ($items.Count -gt 0) { return $items }
        } catch {
            # fall through to table parse
        }
    }

    $tableArgs = @('upgrade', '--accept-source-agreements', '--disable-interactivity')
    if ($Source) { $tableArgs += @('--source', $Source) }
    $tableOut = & $WingetPath @tableArgs 2>&1 | Out-String
    return @(ConvertFrom-UpdateDockWingetTable -Text $tableOut)
}

function Invoke-UpdateDockWingetUpgrade {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WingetPath,
        [Parameter(Mandatory)][string]$PackageId,
        [string]$Source
    )
    $args = @(
        'upgrade',
        '--id', $PackageId,
        '--exact',
        '--silent',
        '--disable-interactivity',
        '--accept-package-agreements',
        '--accept-source-agreements'
    )
    if ($Source) { $args += @('--source', $Source) }
    $output = & $WingetPath @args 2>&1 | Out-String
    [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output   = $output
    }
}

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

Export-ModuleMember -Function @(
    'Get-UpdateDockPaths',
    'Initialize-UpdateDockDirectories',
    'Find-UpdateDockWinget',
    'Read-UpdateDockJson',
    'Write-UpdateDockAtomicJson',
    'Get-UpdateDockDefaultConfig',
    'Get-UpdateDockConfig',
    'Test-UpdateDockPackageAllowed',
    'Get-UpdateDockProcessNames',
    'Test-UpdateDockAppRunning',
    'Get-UpdateDockVisibleWaiting',
    'Get-UpdateDockOverallStatus',
    'Get-UpdateDockUserFacingStatus',
    'Test-UpdateDockWauPresent',
    'New-UpdateDockState',
    'Write-UpdateDockLog',
    'ConvertFrom-UpdateDockWingetTable',
    'Get-UpdateDockAvailableUpgrades',
    'Invoke-UpdateDockWingetUpgrade',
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
    'Merge-UpdateDockWaitingDeferrals'
)
