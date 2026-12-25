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

$paths = Initialize-UpdateDockDirectories -Root $Root
$config = Get-UpdateDockConfig -Root $paths.Root

# Persist managed config into ProgramData on first run so the UI can read it.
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
        'save_settings' { $config = Get-UpdateDockConfig -Root $paths.Root }
        'defer' {
            if ($action.packageId) {
                $minutes = 60
                if ($config.policy.deferralMinutes) { $minutes = [int]$config.policy.deferralMinutes }
                $until = [datetime]::UtcNow.AddMinutes($minutes).ToString('o')
                $deferMap[[string]$action.packageId] = $until
            }
        }
        'update_when_closed' {
            if ($action.packageId) { $whenClosed[[string]$action.packageId] = $true }
        }
        'pause' {
            $pausePath = Join-Path $paths.Root 'pause.json'
            $until = [datetime]::UtcNow.AddHours(1).ToString('o')
            Write-UpdateDockAtomicJson -Path $pausePath -Object ([pscustomobject]@{ until = $until })
        }
    }
}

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
    param([switch]$Install)
    $script = Join-Path $PSScriptRoot 'StoreOffice.ps1'
    if (-not (Test-Path -LiteralPath $script)) { return }
    $params = @{ Root = $paths.Root }
    if ($Install) { $params.Install = $true }
    try {
        & $script @params
    } catch {
        Write-WorkerLog "Store and Office pass failed: $($_.Exception.Message)"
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

$installWindows = $forceCheck -or ($checkFrequency -ne 'Manual')
Invoke-UpdateDockWindowsPass -Install:$installWindows -Resume:$resumeWindows

$installApps = $forceCheck -or ($appsSchedule -ne 'Manual')
$installDrivers = $true
if ($settings -and [string]$settings.driversFirmware -eq 'Off') { $installDrivers = $false }
if ($settings -and $settings.PSObject.Properties['updateDrivers'] -and -not [bool]$settings.updateDrivers) { $installDrivers = $false }
Invoke-UpdateDockDevicePass -Install:$installDrivers

if ($useWau) {
    Write-WorkerLog 'Using the installed app-update engine; standalone upgrades are skipped.'
    Invoke-UpdateDockStoreOfficePass -Install:$installApps
    $extraQueue = @(Merge-UpdateDockStoreOfficeQueue -Queue @())
    $nowWau = [datetime]::UtcNow.ToString('o')
    $wauState = New-UpdateDockState -OverallStatus $(if ($extraQueue.Count -gt 0) { 'updating' } else { 'up_to_date' }) `
        -WingetPath $null -PolicySnapshot $config.policy -Queue $extraQueue -History $history -LastCheckAt $nowWau
    Write-UpdateDockAtomicJson -Path $paths.State -Object $wauState
    if ($signals.Count -gt 0) { Clear-UpdateDockSignals -Root $paths.Root }
    exit 0
}

if ($appsSchedule -eq 'Manual' -and -not $forceCheck) {
    Write-WorkerLog 'App updates are set to Manual.'
    Invoke-UpdateDockStoreOfficePass
    if ($signals.Count -gt 0) { Clear-UpdateDockSignals -Root $paths.Root }
    exit 0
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
$now = [datetime]::UtcNow.ToString('o')

if (-not $winget) {
    Write-WorkerLog 'winget.exe was not found in SYSTEM context.'
    Invoke-UpdateDockStoreOfficePass -Install:$installApps
    $extraQueue = @(Merge-UpdateDockStoreOfficeQueue -Queue @())
    $quiet = New-UpdateDockState -OverallStatus $(if ($extraQueue.Count -gt 0) { 'updating' } else { 'up_to_date' }) `
        -WingetPath $null -PolicySnapshot $config.policy -Queue $extraQueue -History $history -LastCheckAt $now
    Write-UpdateDockAtomicJson -Path $paths.State -Object $quiet
    exit 0
}

Write-WorkerLog "Using winget: $winget"

$checking = New-UpdateDockState -OverallStatus 'checking' -WingetPath $winget -PolicySnapshot $config.policy -History $history -LastCheckAt $now -Waiting $prevWaiting
Write-UpdateDockAtomicJson -Path $paths.State -Object $checking

$upgrades = @()
try {
    $upgrades = @(Get-UpdateDockAvailableUpgrades -WingetPath $winget)
} catch {
    Write-WorkerLog "Failed to query winget upgrade: $($_.Exception.Message)"
    Invoke-UpdateDockStoreOfficePass -Install:$installApps
    $extraQueue = @(Merge-UpdateDockStoreOfficeQueue -Queue @())
    $quiet = New-UpdateDockState -OverallStatus $(if ($extraQueue.Count -gt 0) { 'updating' } else { 'up_to_date' }) `
        -WingetPath $winget -PolicySnapshot $config.policy -Queue $extraQueue -History $history -LastCheckAt $now
    Write-UpdateDockAtomicJson -Path $paths.State -Object $quiet
    exit 0
}

$queue = @()
$waiting = @()

foreach ($pkg in $upgrades) {
    $id = [string]$pkg.Id
    if (-not (Test-UpdateDockPackageAllowed -PackageId $id -Policy $config.policy)) {
        Write-WorkerLog "Skipping $id (policy)."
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
    }
}

Invoke-UpdateDockStoreOfficePass -Install:$false
$queue = @(Merge-UpdateDockStoreOfficeQueue -Queue $queue)

$waiting = @(Merge-UpdateDockWaitingDeferrals -Waiting $waiting -PreviousWaiting $prevWaiting)
$visibleWaiting = @(Get-UpdateDockVisibleWaiting -Waiting $waiting)

$overall = Get-UpdateDockOverallStatus -Queue $queue -Waiting $visibleWaiting -History $history
$state = New-UpdateDockState -OverallStatus $overall -WingetPath $winget -PolicySnapshot $config.policy `
    -Queue $queue -Waiting $waiting -History $history -LastCheckAt $now `
    -LastSuccessAt $(if ($previous) { $previous.lastSuccessAt } else { $null })
Write-UpdateDockAtomicJson -Path $paths.State -Object $state

if ($DryRun -or -not $config.policy.autoUpdate -or $paused) {
    Write-WorkerLog "Dry run, pause, or autoUpdate disabled. Queue=$($queue.Count) Waiting=$($waiting.Count) Paused=$paused"
    exit 0
}

$lastSuccess = $(if ($previous) { $previous.lastSuccessAt } else { $null })

for ($i = 0; $i -lt $queue.Count; $i++) {
    $item = $queue[$i]
    if ($item.PSObject.Properties['source'] -and [string]$item.source -in @('store', 'office')) {
        continue
    }

    # Re-check process right before upgrade. Never kill.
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

    $started = [datetime]::UtcNow.ToString('o')
    $queue[$i].status = 'downloading'
    $queue[$i].phase = 'downloading'
    $queue[$i].progress = 15
    $overall = 'updating'
    $state = New-UpdateDockState -OverallStatus $overall -WingetPath $winget -PolicySnapshot $config.policy `
        -Queue $queue -Waiting $waiting -History $history -LastCheckAt $now -LastSuccessAt $lastSuccess
    Write-UpdateDockAtomicJson -Path $paths.State -Object $state

    $queue[$i].status = 'installing'
    $queue[$i].phase = 'installing'
    $queue[$i].progress = 70
    $state = New-UpdateDockState -OverallStatus 'updating' -WingetPath $winget -PolicySnapshot $config.policy `
        -Queue $queue -Waiting $waiting -History $history -LastCheckAt $now -LastSuccessAt $lastSuccess
    Write-UpdateDockAtomicJson -Path $paths.State -Object $state

    $source = $null
    if ($item.PSObject.Properties['source'] -and [string]$item.source -eq 'store') { $source = 'msstore' }
    if ($item.PSObject.Properties['source'] -and [string]$item.source -eq 'office') {
        $officeClient = Get-UpdateDockOfficeClientPath
        if ($officeClient -and -not (Test-UpdateDockOfficeRunning)) {
            $officeArgs = Get-UpdateDockOfficeUpdateArgs
            $officeOut = & $officeClient @officeArgs 2>&1 | Out-String
            $result = [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $officeOut }
        } else {
            Write-WorkerLog 'Microsoft 365 is open or unavailable; leaving Office apps running.'
            $queue[$i].status = 'waiting_for_close'
            $queue[$i].phase = 'waiting_for_close'
            continue
        }
    } else {
        $result = Invoke-UpdateDockWingetUpgrade -WingetPath $winget -PackageId $item.packageId -Source $source
    }
    $logFile = Write-UpdateDockLog -LogsDir $paths.Logs -PackageId $item.packageId -Content $result.Output
    $finished = [datetime]::UtcNow.ToString('o')
    $ok = ($result.ExitCode -eq 0)

    $queue[$i].logFile = $logFile
    $queue[$i].progress = 100
    if ($ok) {
        $queue[$i].status = 'completed'
        $queue[$i].phase = 'completed'
        $lastSuccess = $finished
    } else {
        $queue[$i].status = 'failed'
        $queue[$i].phase = 'failed'
    }

    $history = @(
        [pscustomobject]@{
            id          = [guid]::NewGuid().ToString()
            packageId   = $item.packageId
            name        = $item.name
            fromVersion = $item.currentVersion
            toVersion   = $item.availableVersion
            result      = $(if ($ok) { 'updated' } else { 'failed' })
            startedAt   = $started
            finishedAt  = $finished
            exitCode    = [int]$result.ExitCode
            logFile     = $logFile
            message     = $(if ($ok) { 'Successfully installed' } else { "winget exit $($result.ExitCode)" })
        }
    ) + $history

    # Keep a bounded history
    if ($history.Count -gt 100) { $history = $history[0..99] }

    $visibleWaiting = @(Get-UpdateDockVisibleWaiting -Waiting $waiting)
    $overall = Get-UpdateDockOverallStatus -Queue $queue -Waiting $visibleWaiting -History $history
    $state = New-UpdateDockState -OverallStatus $overall -WingetPath $winget -PolicySnapshot $config.policy `
        -Queue $queue -Waiting $waiting -History $history -LastCheckAt $now -LastSuccessAt $lastSuccess
    Write-UpdateDockAtomicJson -Path $paths.State -Object $state
    if ($ok) { Start-Sleep -Milliseconds 780 }
}

# Drop completed and failed items from the live queue. Failures stay in history and logs only.
$liveQueue = @($queue | Where-Object { $_.status -notin @('completed', 'failed') })
$visibleWaiting = @(Get-UpdateDockVisibleWaiting -Waiting $waiting)
$overall = Get-UpdateDockUserFacingStatus -Status (Get-UpdateDockOverallStatus -Queue $liveQueue -Waiting $visibleWaiting -History $history)

Invoke-UpdateDockStoreOfficePass -Install:$true
$liveQueue = @(Merge-UpdateDockStoreOfficeQueue -Queue $liveQueue)
$visibleWaiting = @(Get-UpdateDockVisibleWaiting -Waiting $waiting)
$overall = Get-UpdateDockUserFacingStatus -Status (Get-UpdateDockOverallStatus -Queue $liveQueue -Waiting $visibleWaiting -History $history)

$final = New-UpdateDockState -OverallStatus $overall -WingetPath $winget -PolicySnapshot $config.policy `
    -Queue $liveQueue -Waiting $waiting -History $history -LastCheckAt $now -LastSuccessAt $lastSuccess
Write-UpdateDockAtomicJson -Path $paths.State -Object $final
Write-WorkerLog "Finished. Status=$overall Queue=$($liveQueue.Count) Waiting=$($waiting.Count)"
exit 0
