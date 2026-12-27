#Requires -Version 5.1
<#
.SYNOPSIS
    UpdateDock SYSTEM worker. Discovers winget, applies policy, upgrades silently,
    and defers packages whose apps are currently running.
.PARAMETER DryRun
    Discover and write state without invoking winget upgrade.
.PARAMETER Root
    Override ProgramData root (tests / non-default layouts).
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [string]$Root
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'UpdateDock.Common.psm1'
Import-Module $modulePath -Force

function Write-WorkerLog {
    param([string]$Message)
    $stamp = [datetime]::UtcNow.ToString('s') + 'Z'
    Write-Output "[$stamp] $Message"
}

$gate = Enter-UpdateDockWorkerMutex
if (-not $gate.Owned) {
    Write-WorkerLog 'Another worker run is already active.'
    return
}

$startUserWorker = $false
try {
    $paths = Initialize-UpdateDockDirectories -Root $Root
    Invoke-UpdateDockLogHygiene -LogsDir $paths.Logs
    $config = Get-UpdateDockConfig -Root $paths.Root
    Save-UpdateDockMergedConfig -Config $config -Root $paths.Root

    if ($config.PSObject.Properties['centralConfigUrl'] -and $config.centralConfigUrl) {
        $remote = Get-UpdateDockCentralConfig -Url ([string]$config.centralConfigUrl) -Root $paths.Root
        if ($remote -and $remote.policy) {
            if ($remote.policy.allowlist) { $config.policy.allowlist = @(Protect-UpdateDockPolicyList -List $remote.policy.allowlist) }
            if ($remote.policy.blocklist) { $config.policy.blocklist = @(Protect-UpdateDockPolicyList -List $remote.policy.blocklist) }
        }
        $config.policy | Add-Member -NotePropertyName killRunningApps -NotePropertyValue $false -Force
    }

    $lists = Sync-UpdateDockListPath -Root $paths.Root
    if ($lists -and @($lists.excluded).Count -gt 0) {
        $merged = @($config.policy.blocklist) + @($lists.excluded)
        $config.policy.blocklist = @(Protect-UpdateDockPolicyList -List $merged)
    }

    if (-not (Test-Path -LiteralPath $paths.Config)) {
        Write-UpdateDockAtomicJson -Path $paths.Config -Object $config
    }

    $previous = $null
    if (Test-Path -LiteralPath $paths.State) {
        try { $previous = Read-UpdateDockJson -Path $paths.State } catch { $previous = $null }
    }

    $history = @()
    if ($previous -and $previous.history) { $history = @($previous.history) }
    $prevWaiting = @()
    if ($previous -and $previous.waiting) { $prevWaiting = @($previous.waiting) }

    $signals = @(Read-UpdateDockSignals -Root $paths.Root)
    $forceCheck = $false
    $resumeWindows = $false
    $restartNow = $false
    $deferMap = @{}
    $whenClosed = @{}

    foreach ($action in $signals) {
        if (-not $action -or -not $action.type) { continue }
        switch ([string]$action.type) {
            'check_now' { $forceCheck = $true }
            'resume_windows' { $resumeWindows = $true; $forceCheck = $true }
            'restart_now' { $restartNow = $true }
            'save_settings' {
                if ($action.settings) {
                    $config = Merge-UpdateDockUserSettings -Config $config -Root $paths.Root -Settings $action.settings
                } else {
                    $config = Get-UpdateDockConfig -Root $paths.Root
                }
            }
            'defer' {
                if ($action.packageId -and (Test-UpdateDockPackageId -PackageId ([string]$action.packageId))) {
                    $minutes = 60
                    if ($config.policy.deferralMinutes) { $minutes = [int]$config.policy.deferralMinutes }
                    $until = [datetime]::UtcNow.AddMinutes($minutes).ToString('o')
                    $deferMap[[string]$action.packageId] = $until
                }
            }
            'update_when_closed' {
                if ($action.packageId -and (Test-UpdateDockPackageId -PackageId ([string]$action.packageId))) {
                    $whenClosed[[string]$action.packageId] = $true
                }
            }
            'pause' {
                $pausePath = Join-Path $paths.Root 'pause.json'
                $until = [datetime]::UtcNow.AddHours(1).ToString('o')
                Write-UpdateDockAtomicJson -Path $pausePath -Object ([pscustomobject]@{ until = $until })
            }
        }
    }
    Save-UpdateDockMergedConfig -Config $config -Root $paths.Root

    $batterySkip = 20
    if ($null -ne $config.policy.batterySkipBelow) { $batterySkip = [int]$config.policy.batterySkipBelow }
    $preflight = Get-UpdateDockPreflight -Force:$forceCheck -BatterySkipBelow $batterySkip
    $timeoutMin = 15
    if ($config.policy.installTimeoutMinutes) { $timeoutMin = [int]$config.policy.installTimeoutMinutes }
    $timeoutSec = [Math]::Max(1, $timeoutMin * 60)
    $breakerLimit = 3
    if ($config.policy.circuitBreakerFailures) { $breakerLimit = [int]$config.policy.circuitBreakerFailures }
    $breakerHours = 24
    if ($config.policy.circuitBreakerHours) { $breakerHours = [int]$config.policy.circuitBreakerHours }
    $modsDirs = @(
        (Join-Path $paths.Root 'mods'),
        (Join-Path $PSScriptRoot 'mods')
    )

    $settings = $null
    if ($config.settings) { $settings = $config.settings }
    $appEngine = 'Auto'
    if ($settings -and $settings.appEngine) { $appEngine = [string]$settings.appEngine }
    $appsSchedule = 'Automatic'
    if ($settings -and $settings.appsSchedule) { $appsSchedule = [string]$settings.appsSchedule }
    $checkFrequency = 'Daily'
    if ($settings -and $settings.checkFrequency) { $checkFrequency = [string]$settings.checkFrequency }
    $useWau = $false
    if ($appEngine -eq 'WAU') { $useWau = $true }
    elseif ($appEngine -ne 'Standalone' -and (Test-UpdateDockWauPresent)) { $useWau = $true }

    function Invoke-UpdateDockWindowsPass {
        param([switch]$Install, [switch]$Resume)
        $wu = Join-Path $PSScriptRoot 'WindowsUpdate.ps1'
        if (-not (Test-Path -LiteralPath $wu)) { return }
        $params = @{ Root = $paths.Root }
        if ($Install) { $params.Install = $true }
        if ($Resume) { $params.Resume = $true }
        try {
            & $wu @params
        } catch {
            Write-WorkerLog "Windows Update pass failed: $($_.Exception.Message)"
        }
    }

    function Invoke-UpdateDockStoreOfficePass {
        param(
            [switch]$Install,
            [switch]$StoreOnly,
            [switch]$OfficeOnly
        )
        $script = Join-Path $PSScriptRoot 'StoreOffice.ps1'
        if (-not (Test-Path -LiteralPath $script)) { return }
        $params = @{ Root = $paths.Root }
        if ($Install) { $params.Install = $true }
        if ($StoreOnly) { $params.StoreOnly = $true }
        if ($OfficeOnly) { $params.OfficeOnly = $true }
        try {
            & $script @params
        } catch {
            Write-WorkerLog "Store and Office pass failed: $($_.Exception.Message)"
        }
    }

    function Write-UpdateDockCheckPhase {
        param(
            [string]$Phase,
            [string]$Text
        )
        Set-UpdateDockCheckStatus -Root $paths.Root -Phase $Phase -Text $Text -WingetPath $null -PolicySnapshot $config.policy -History $history -Waiting $prevWaiting
    }

    function Invoke-CheckedStoreOffice {
        if ($storeOn) {
            Write-UpdateDockCheckPhase -Phase 'store' -Text 'Checking Store...'
            Invoke-UpdateDockStoreOfficePass -Install:$installApps -StoreOnly
        }
        if ($officeOn) {
            Write-UpdateDockCheckPhase -Phase 'office' -Text 'Checking Office...'
            Invoke-UpdateDockStoreOfficePass -Install:$installApps -OfficeOnly
        }
    }

    function Invoke-CheckedWindowsAndDrivers {
        Write-UpdateDockCheckPhase -Phase 'windows' -Text 'Checking Windows updates...'
        Invoke-UpdateDockWindowsPass -Install:$installWindows -Resume:$resumeWindows
        if ($driversPresent) {
            Write-UpdateDockCheckPhase -Phase 'drivers' -Text 'Checking drivers...'
            Invoke-UpdateDockDevicePass -Install:$installDrivers
        } else {
            Invoke-UpdateDockDevicePass -Install:$false
        }
    }

    function Invoke-UpdateDockDevicePass {
        param([switch]$Install)
        $script = Join-Path $PSScriptRoot 'DeviceUpdate.ps1'
        if (-not (Test-Path -LiteralPath $script)) { return }
        $params = @{ Root = $paths.Root }
        if ($Install) { $params.Install = $true }
        try {
            & $script @params
        } catch {
            Write-WorkerLog "Device pass failed: $($_.Exception.Message)"
        }
    }

    function Merge-UpdateDockStoreOfficeQueue {
        param([array]$Queue)
        $extraPath = Join-Path $paths.Root 'store-office-state.json'
        if (-not (Test-Path -LiteralPath $extraPath)) { return @($Queue) }
        try {
            $extra = Read-UpdateDockJson -Path $extraPath
            $seen = @{}
            $out = @()
            foreach ($item in @($Queue)) {
                if ($item.packageId) { $seen[[string]$item.packageId] = $true }
                $out += $item
            }
            if ($extra -and $extra.queue) {
                foreach ($item in @($extra.queue)) {
                    if (-not $item -or -not $item.packageId) { continue }
                    if ($item.status -in @('failed', 'waiting_for_close')) { continue }
                    if ($seen.ContainsKey([string]$item.packageId)) { continue }
                    $out += $item
                }
            }
            return $out
        } catch {
            return @($Queue)
        }
    }

    if ($restartNow -and $env:OS -eq 'Windows_NT') {
        Write-WorkerLog 'Restart requested.'
        shutdown.exe /r /t 0
    }

    $installWindows = ($forceCheck -or ($checkFrequency -ne 'Manual')) -and $preflight.AllowDownloads
    $installApps = $forceCheck -or ($appsSchedule -ne 'Manual')
    if (-not $preflight.AllowDownloads) { $installApps = $false }
    $installDrivers = $true
    if ($settings -and [string]$settings.driversFirmware -eq 'Off') { $installDrivers = $false }
    if ($settings -and $settings.PSObject.Properties['updateDrivers'] -and -not [bool]$settings.updateDrivers) { $installDrivers = $false }
    if (-not $preflight.AllowHeavy) { $installDrivers = $false }
    if ($preflight.Reason) { Write-WorkerLog "Preflight hold: $($preflight.Reason)" }

    $storeOn = $true
    $officeOn = $true
    if ($settings -and [string]$settings.includeStoreOffice -eq 'Off') {
        $storeOn = $false
        $officeOn = $false
    } else {
        if ($settings -and $settings.PSObject.Properties['updateStore'] -and -not [bool]$settings.updateStore) { $storeOn = $false }
        if ($settings -and $settings.PSObject.Properties['updateOffice'] -and -not [bool]$settings.updateOffice) { $officeOn = $false }
    }
    $driversPresent = $installDrivers
    try {
        $vendor = Get-UpdateDockDeviceVendor -Manufacturer $null
        if (-not $vendor) {
            $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
            if ($cs) { $vendor = Get-UpdateDockDeviceVendor -Manufacturer ([string]$cs.Manufacturer) }
        }
        if ($vendor -eq 'none') { $driversPresent = $false }
    } catch {}

    if ($forceCheck) {
        Write-UpdateDockCheckPhase -Phase 'starting' -Text 'Checking for updates...'
    }

    if ($useWau) {
        Write-WorkerLog 'Using the installed app-update engine; standalone upgrades are skipped.'
        Write-UpdateDockCheckPhase -Phase 'apps' -Text 'Checking apps...'
        Invoke-CheckedStoreOffice
        Invoke-CheckedWindowsAndDrivers
        $extraQueue = @(Merge-UpdateDockStoreOfficeQueue -Queue @())
        $nowWau = [datetime]::UtcNow.ToString('o')
        $wauState = New-UpdateDockState -OverallStatus $(if ($extraQueue.Count -gt 0) { 'updating' } else { 'up_to_date' }) `
            -WingetPath $null -PolicySnapshot $config.policy -Queue $extraQueue -History $history -LastCheckAt $nowWau
        Write-UpdateDockAtomicJson -Path $paths.State -Object $wauState
        if ($signals.Count -gt 0) { Clear-UpdateDockSignals -Root $paths.Root }
        return
    }

    if ($appsSchedule -eq 'Manual' -and -not $forceCheck) {
        Write-WorkerLog 'App updates are set to Manual.'
        Invoke-CheckedStoreOffice
        Invoke-CheckedWindowsAndDrivers
        if ($signals.Count -gt 0) { Clear-UpdateDockSignals -Root $paths.Root }
        return
    }

    $paused = $false
    $pauseFile = Join-Path $paths.Root 'pause.json'
    if (Test-Path -LiteralPath $pauseFile) {
        try {
            $pauseDoc = Read-UpdateDockJson -Path $pauseFile
            if ($pauseDoc.until -and ([datetime]$pauseDoc.until).ToUniversalTime() -gt [datetime]::UtcNow) {
                $paused = $true
            }
        } catch { $paused = $false }
    }
    if ($signals.Count -gt 0) { Clear-UpdateDockSignals -Root $paths.Root }

    $winget = Find-UpdateDockWinget
    if (-not $winget -and (Test-UpdateDockWingetRepairDue -Root $paths.Root)) {
        Write-WorkerLog 'winget.exe was not found in SYSTEM context; attempting repair.'
        try {
            $winget = Repair-UpdateDockWinget -Root $paths.Root
        } catch {
            Write-WorkerLog "winget repair failed: $($_.Exception.Message)"
            $winget = $null
        }
        $stampResult = 'missing'
        if ($winget) { $stampResult = 'found' }
        try { Set-UpdateDockWingetRepairStamp -Root $paths.Root -Result $stampResult } catch {}
    }
    $now = [datetime]::UtcNow.ToString('o')

    if (-not $winget) {
        Write-WorkerLog 'winget.exe was not found in SYSTEM context.'
        Write-UpdateDockCheckPhase -Phase 'apps' -Text 'Checking apps...'
        Invoke-CheckedStoreOffice
        Invoke-CheckedWindowsAndDrivers
        $extraQueue = @(Merge-UpdateDockStoreOfficeQueue -Queue @())
        $quiet = New-UpdateDockState -OverallStatus $(if ($extraQueue.Count -gt 0) { 'updating' } else { 'up_to_date' }) `
            -WingetPath $null -PolicySnapshot $config.policy -Queue $extraQueue -History $history -LastCheckAt $now
        Write-UpdateDockAtomicJson -Path $paths.State -Object $quiet
        return
    }

    Write-WorkerLog "Using winget: $winget"

    Write-UpdateDockCheckPhase -Phase 'apps' -Text 'Checking apps...'
    $checking = New-UpdateDockState -OverallStatus 'checking' -WingetPath $winget -PolicySnapshot $config.policy -History $history -LastCheckAt $now -Waiting $prevWaiting -CheckPhase 'apps' -CheckStatusText 'Checking apps...'
    Write-UpdateDockAtomicJson -Path $paths.State -Object $checking

    $upgrades = @()
    try {
        $upgrades = @(Get-UpdateDockAvailableUpgrades -WingetPath $winget -Scope 'machine')
        if ($upgrades.Count -eq 0) {
            $upgrades = @(Get-UpdateDockAvailableUpgrades -WingetPath $winget)
        }
    } catch {
        Write-WorkerLog "Failed to query winget upgrade: $($_.Exception.Message)"
        Invoke-CheckedStoreOffice
        Invoke-CheckedWindowsAndDrivers
        $extraQueue = @(Merge-UpdateDockStoreOfficeQueue -Queue @())
        $quiet = New-UpdateDockState -OverallStatus $(if ($extraQueue.Count -gt 0) { 'updating' } else { 'up_to_date' }) `
            -WingetPath $winget -PolicySnapshot $config.policy -Queue $extraQueue -History $history -LastCheckAt $now
        Write-UpdateDockAtomicJson -Path $paths.State -Object $quiet
        return
    }

    $queue = @()
    $waiting = @()
    $userScope = @()

    foreach ($pkg in $upgrades) {
        if (-not $pkg) { continue }
        $id = [string]$pkg.Id
        if (-not (Test-UpdateDockPackageAllowed -PackageId $id -Policy $config.policy)) {
            Write-WorkerLog "Skipping $id (policy)."
            continue
        }
        if (Test-UpdateDockCircuitOpen -Root $paths.Root -PackageId $id) {
            Write-WorkerLog "Skipping $id (cooldown)."
            continue
        }

        $discoveredScope = $null
        if ($pkg.PSObject.Properties['Scope']) { $discoveredScope = [string]$pkg.Scope }
        $scope = Get-UpdateDockPackageScope -PackageId $id -DiscoveredScope $discoveredScope
        if ($scope -eq 'user') {
            $userScope += [pscustomobject]@{
                packageId        = $id
                name             = [string]$pkg.Name
                currentVersion   = [string]$pkg.Version
                availableVersion = [string]$pkg.AvailableVersion
                scope            = 'user'
            }
            continue
        }

        $deferUntil = $null
        $deferCount = 0
        $hiddenDefault = $true
        if ($null -ne $config.policy.hiddenDeferral) { $hiddenDefault = [bool]$config.policy.hiddenDeferral }
        $updateWhenClosed = -not $hiddenDefault
        $hidden = $hiddenDefault
        $old = $prevWaiting | Where-Object { $_.packageId -eq $id } | Select-Object -First 1
        if ($old) {
            $deferUntil = $old.deferUntil
            if ($null -ne $old.deferCount) { $deferCount = [int]$old.deferCount }
            if ($null -ne $old.updateWhenClosed) { $updateWhenClosed = [bool]$old.updateWhenClosed }
            if ($null -ne $old.hidden) { $hidden = [bool]$old.hidden }
        }
        if ($deferMap.ContainsKey($id)) {
            $max = 3
            if ($null -ne $config.policy.maxDeferralCount) { $max = [int]$config.policy.maxDeferralCount }
            if ($deferCount -lt $max) {
                $deferUntil = $deferMap[$id]
                $deferCount++
            }
        }
        if ($whenClosed.ContainsKey($id)) {
            $updateWhenClosed = $true
            $hidden = $false
        }
        if ($deferMap.ContainsKey($id)) { $hidden = $false }

        $running = $false
        try { $running = Test-UpdateDockAppRunning -PackageId $id -PackageName $pkg.Name } catch { $running = $false }

        $deferredActive = $false
        if ($deferUntil) {
            try {
                $deferredActive = ([datetime]$deferUntil).ToUniversalTime() -gt [datetime]::UtcNow
            } catch { $deferredActive = $false }
        }

        if ($running -and $hiddenDefault -and -not $deferredActive -and -not $deferMap.ContainsKey($id) -and -not $whenClosed.ContainsKey($id)) {
            $minutes = 60
            if ($config.policy.deferralMinutes) { $minutes = [int]$config.policy.deferralMinutes }
            $deferUntil = [datetime]::UtcNow.AddMinutes($minutes).ToString('o')
            $deferredActive = $true
            $hidden = $true
            $updateWhenClosed = $false
            Write-WorkerLog "$id is open; hidden deferral until $deferUntil."
        }

        if ($running -or $deferredActive) {
            $waiting += [pscustomobject]@{
                packageId         = $id
                name              = [string]$pkg.Name
                currentVersion    = [string]$pkg.Version
                availableVersion  = [string]$pkg.AvailableVersion
                processNames      = @(Get-UpdateDockProcessNames -PackageId $id -PackageName $pkg.Name)
                deferUntil        = $deferUntil
                deferCount        = $deferCount
                updateWhenClosed  = $updateWhenClosed
                hidden            = $hidden
            }
            continue
        }

        $queue += [pscustomobject]@{
            packageId         = $id
            name              = [string]$pkg.Name
            currentVersion    = [string]$pkg.Version
            availableVersion  = [string]$pkg.AvailableVersion
            status            = 'queued'
            progress          = 0
            phase             = 'queued'
            bytesPerSecond    = $null
            logFile           = $null
            scope             = 'machine'
        }
    }

    $requestPath = Join-Path $paths.Root 'user-scope-request.json'
    Write-UpdateDockAtomicJson -Path $requestPath -Object ([pscustomobject]@{
        requestedAt = $now
        packages    = @($userScope)
        force       = [bool]$forceCheck
    })

    Invoke-CheckedStoreOffice
    Invoke-CheckedWindowsAndDrivers
    $queue = @(Merge-UpdateDockStoreOfficeQueue -Queue $queue)
    $queue = @(Merge-UpdateDockUserScopeState -Queue $queue -Root $paths.Root)

    $waiting = @(Merge-UpdateDockWaitingDeferrals -Waiting $waiting -PreviousWaiting $prevWaiting)
    $visibleWaiting = @(Get-UpdateDockVisibleWaiting -Waiting $waiting)

    $overall = Get-UpdateDockOverallStatus -Queue $queue -Waiting $visibleWaiting -History $history
    $activeText = $null
    $activePhase = $null
    if ($overall -eq 'updating') {
        $activeText = 'Updating apps...'
        $activePhase = 'apps'
    }
    $state = New-UpdateDockState -OverallStatus $overall -WingetPath $winget -PolicySnapshot $config.policy `
        -Queue $queue -Waiting $waiting -History $history -LastCheckAt $now `
        -LastSuccessAt $(if ($previous) { $previous.lastSuccessAt } else { $null }) `
        -CheckPhase $activePhase -CheckStatusText $activeText
    Write-UpdateDockAtomicJson -Path $paths.State -Object $state

    if ($DryRun -or -not $config.policy.autoUpdate -or $paused -or -not $preflight.AllowHeavy) {
        Write-WorkerLog "Dry run, pause, battery, metered, or autoUpdate disabled. Queue=$($queue.Count) Waiting=$($waiting.Count) Paused=$paused"
        $startUserWorker = $true
        return
    }

    $lastSuccess = $(if ($previous) { $previous.lastSuccessAt } else { $null })
    $needsRestart = $false

    for ($i = 0; $i -lt $queue.Count; $i++) {
        $item = $queue[$i]
        if ($item.PSObject.Properties['source'] -and [string]$item.source -in @('store', 'office')) {
            continue
        }
        if ($item.PSObject.Properties['scope'] -and [string]$item.scope -eq 'user') {
            continue
        }
        if (-not (Test-UpdateDockPackageId -PackageId ([string]$item.packageId))) {
            $queue[$i].status = 'failed'
            $queue[$i].phase = 'failed'
            continue
        }

        if (Test-UpdateDockAppRunning -PackageId $item.packageId -PackageName $item.name) {
            Write-WorkerLog "$($item.packageId) opened during the run; deferring."
            $minutes = 60
            if ($config.policy.deferralMinutes) { $minutes = [int]$config.policy.deferralMinutes }
            $hiddenDefault = $true
            if ($null -ne $config.policy.hiddenDeferral) { $hiddenDefault = [bool]$config.policy.hiddenDeferral }
            $waiting += [pscustomobject]@{
                packageId        = $item.packageId
                name             = $item.name
                currentVersion   = $item.currentVersion
                availableVersion = $item.availableVersion
                processNames     = @(Get-UpdateDockProcessNames -PackageId $item.packageId -PackageName $item.name)
                deferUntil       = $(if ($hiddenDefault) { [datetime]::UtcNow.AddMinutes($minutes).ToString('o') } else { $null })
                deferCount       = 0
                updateWhenClosed = -not $hiddenDefault
                hidden           = $hiddenDefault
            }
            $queue[$i].status = 'waiting_for_close'
            $queue[$i].phase = 'waiting_for_close'
            $visibleWaiting = @(Get-UpdateDockVisibleWaiting -Waiting $waiting)
            $overall = Get-UpdateDockOverallStatus -Queue $queue -Waiting $visibleWaiting -History $history
            $state = New-UpdateDockState -OverallStatus $overall -WingetPath $winget -PolicySnapshot $config.policy `
                -Queue $queue -Waiting $waiting -History $history -LastCheckAt $now -LastSuccessAt $lastSuccess
            Write-UpdateDockAtomicJson -Path $paths.State -Object $state
            continue
        }

        $pre = Invoke-UpdateDockModHook -PackageId $item.packageId -Phase 'preinstall' -ModsDirs $modsDirs -TimeoutSec 60
        if ($pre.Ran -and -not $pre.Ok) {
            Write-WorkerLog "$($item.packageId) preinstall hook did not complete; skipping this package."
            $queue[$i].status = 'failed'
            $queue[$i].phase = 'failed'
            continue
        }

        $started = [datetime]::UtcNow.ToString('o')
        $queue[$i].status = 'downloading'
        $queue[$i].phase = 'downloading'
        $queue[$i].progress = 15
        $overall = 'updating'
        $state = New-UpdateDockState -OverallStatus $overall -WingetPath $winget -PolicySnapshot $config.policy `
            -Queue $queue -Waiting $waiting -History $history -LastCheckAt $now -LastSuccessAt $lastSuccess `
            -CheckPhase 'apps' -CheckStatusText 'Updating apps...'
        Write-UpdateDockAtomicJson -Path $paths.State -Object $state

        $queue[$i].status = 'installing'
        $queue[$i].phase = 'installing'
        $queue[$i].progress = 70
        $state = New-UpdateDockState -OverallStatus 'updating' -WingetPath $winget -PolicySnapshot $config.policy `
            -Queue $queue -Waiting $waiting -History $history -LastCheckAt $now -LastSuccessAt $lastSuccess `
            -CheckPhase 'apps' -CheckStatusText 'Updating apps...'
        Write-UpdateDockAtomicJson -Path $paths.State -Object $state

        $source = $null
        if ($item.PSObject.Properties['source'] -and [string]$item.source -eq 'store') { $source = 'msstore' }
        if ($item.PSObject.Properties['source'] -and [string]$item.source -eq 'office') {
            $officeClient = Get-UpdateDockOfficeClientPath
            if ($officeClient -and -not (Test-UpdateDockOfficeRunning)) {
                $officeArgs = Get-UpdateDockOfficeUpdateArgs
                $officeRun = Invoke-UpdateDockProcess -FilePath $officeClient -ArgumentList $officeArgs -TimeoutSec $timeoutSec
                $result = [pscustomobject]@{
                    ExitCode = $officeRun.ExitCode
                    Output   = $officeRun.Output
                    TimedOut = $officeRun.TimedOut
                    Class    = $(if ($officeRun.TimedOut) { 'failed' } else { Get-UpdateDockExitClass -ExitCode $officeRun.ExitCode })
                }
            } else {
                Write-WorkerLog 'Microsoft 365 is open or unavailable; leaving Office apps running.'
                $queue[$i].status = 'waiting_for_close'
                $queue[$i].phase = 'waiting_for_close'
                continue
            }
        } else {
            $result = Invoke-UpdateDockWingetUpgrade -WingetPath $winget -PackageId $item.packageId -Source $source -Scope 'machine' -TimeoutSec $timeoutSec
        }

        $class = 'failed'
        if ($result.PSObject.Properties['Class'] -and $result.Class) { $class = [string]$result.Class }
        else { $class = Get-UpdateDockExitClass -ExitCode $result.ExitCode }
        if ($result.PSObject.Properties['TimedOut'] -and $result.TimedOut) { $class = 'failed' }

        if ($class -eq 'skipped') {
            $userScope += [pscustomobject]@{
                packageId        = $item.packageId
                name             = $item.name
                currentVersion   = $item.currentVersion
                availableVersion = $item.availableVersion
                scope            = 'user'
            }
        }

        $logFile = Write-UpdateDockLog -LogsDir $paths.Logs -PackageId $item.packageId -Content $result.Output
        $finished = [datetime]::UtcNow.ToString('o')
        $ok = ($class -in @('success', 'reboot'))
        $skipped = ($class -eq 'skipped')

        $queue[$i].logFile = $logFile
        $queue[$i].progress = 100
        if ($ok) {
            $queue[$i].status = 'completed'
            $queue[$i].phase = 'completed'
            $lastSuccess = $finished
            if ($class -eq 'reboot') { $needsRestart = $true }
            $null = Invoke-UpdateDockModHook -PackageId $item.packageId -Phase 'installed' -ModsDirs $modsDirs -TimeoutSec 60
        } elseif ($skipped) {
            $queue[$i].status = 'completed'
            $queue[$i].phase = 'skipped'
        } else {
            $queue[$i].status = 'failed'
            $queue[$i].phase = 'failed'
        }

        Register-UpdateDockPackageResult -Root $paths.Root -PackageId $item.packageId -Class $class -ExitCode $result.ExitCode -FailureLimit $breakerLimit -CooldownHours $breakerHours

        $historyResult = 'failed'
        if ($ok) { $historyResult = 'updated' }
        elseif ($skipped) { $historyResult = 'skipped' }

        $history = @(
            [pscustomobject]@{
                id          = [guid]::NewGuid().ToString()
                packageId   = $item.packageId
                name        = $item.name
                fromVersion = $item.currentVersion
                toVersion   = $item.availableVersion
                result      = $historyResult
                startedAt   = $started
                finishedAt  = $finished
                exitCode    = (ConvertTo-UpdateDockSignedExitCode -ExitCode $result.ExitCode)
                logFile     = $logFile
                message     = $(if ($ok) { 'Successfully installed' } elseif ($skipped) { 'Skipped' } else { "winget exit $($result.ExitCode)" })
            }
        ) + $history

        if ($history.Count -gt 100) { $history = $history[0..99] }

        $visibleWaiting = @(Get-UpdateDockVisibleWaiting -Waiting $waiting)
        $overall = Get-UpdateDockOverallStatus -Queue $queue -Waiting $visibleWaiting -History $history
        $state = New-UpdateDockState -OverallStatus $overall -WingetPath $winget -PolicySnapshot $config.policy `
            -Queue $queue -Waiting $waiting -History $history -LastCheckAt $now -LastSuccessAt $lastSuccess
        Write-UpdateDockAtomicJson -Path $paths.State -Object $state
        if ($ok) { Start-Sleep -Milliseconds 780 }
    }

    Write-UpdateDockAtomicJson -Path $requestPath -Object ([pscustomobject]@{
        requestedAt = $now
        packages    = @($userScope)
        force       = [bool]$forceCheck
    })

    if ($needsRestart) { Set-UpdateDockRestartTonight -Root $paths.Root }

    $liveQueue = @($queue | Where-Object { $_.status -notin @('completed', 'failed') })
    $visibleWaiting = @(Get-UpdateDockVisibleWaiting -Waiting $waiting)
    $overall = Get-UpdateDockUserFacingStatus -Status (Get-UpdateDockOverallStatus -Queue $liveQueue -Waiting $visibleWaiting -History $history)

    Invoke-UpdateDockStoreOfficePass -Install:$installApps
    $liveQueue = @(Merge-UpdateDockStoreOfficeQueue -Queue $liveQueue)
    $liveQueue = @(Merge-UpdateDockUserScopeState -Queue $liveQueue -Root $paths.Root)
    $visibleWaiting = @(Get-UpdateDockVisibleWaiting -Waiting $waiting)
    $overall = Get-UpdateDockUserFacingStatus -Status (Get-UpdateDockOverallStatus -Queue $liveQueue -Waiting $visibleWaiting -History $history)

    $final = New-UpdateDockState -OverallStatus $overall -WingetPath $winget -PolicySnapshot $config.policy `
        -Queue $liveQueue -Waiting $waiting -History $history -LastCheckAt $now -LastSuccessAt $lastSuccess
    Write-UpdateDockAtomicJson -Path $paths.State -Object $final
    Write-WorkerLog "Finished. Status=$overall Queue=$($liveQueue.Count) Waiting=$($waiting.Count)"
    $startUserWorker = $true
} finally {
    Exit-UpdateDockWorkerMutex -Gate $gate
}

if ($startUserWorker) {
    $null = Start-UpdateDockUserWorker
}
