#Requires -Version 5.1
<#
.SYNOPSIS
    Updates Microsoft Store apps and Microsoft 365 / Office Click-to-Run.
    Writes store-office-state.json. Never closes open Office apps. Failures stay on disk.
#>
[CmdletBinding()]
param(
    [string]$Root,
    [switch]$Install,
    [switch]$StoreOnly,
    [switch]$OfficeOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'UpdateDock.Common.psm1'
Import-Module $modulePath -Force

$paths = Initialize-UpdateDockDirectories -Root $Root
$statePath = Join-Path $paths.Root 'store-office-state.json'
$logPath = Join-Path $paths.Logs 'store-office.log'
$config = Get-UpdateDockConfig -Root $paths.Root

function Write-StoreOfficeLog {
    param([string]$Message)
    $stamp = [datetime]::UtcNow.ToString('s') + 'Z'
    Add-Content -LiteralPath $logPath -Value "[$stamp] $Message" -Encoding UTF8
}

function New-StoreOfficeState {
    param(
        [array]$Queue = @(),
        [bool]$Failed = $false,
        [string]$FailureLog
    )
    [pscustomobject]@{
        queue      = @($Queue)
        lastCheckAt = [datetime]::UtcNow.ToString('o')
        failed     = $Failed
        failureLog = $FailureLog
    }
}

function New-AppItem {
    param(
        [string]$Id,
        [string]$Name,
        [string]$Source,
        [string]$Status = 'queued',
        [int]$Progress = 0,
        [string]$CurrentVersion = '',
        [string]$AvailableVersion = ''
    )
    [pscustomobject]@{
        packageId         = $Id
        name              = $Name
        currentVersion    = $CurrentVersion
        availableVersion  = $AvailableVersion
        status            = $Status
        progress          = $Progress
        phase             = $Status
        bytesPerSecond    = $null
        logFile           = 'store-office.log'
        source            = $Source
    }
}

function Invoke-StoreAgentScan {
    try {
        $cim = Get-CimInstance -Namespace 'Root\cimv2\mdm\dmmap' -ClassName 'MDM_EnterpriseModernAppManagement_AppManagement01' -ErrorAction Stop
        if ($cim) {
            $null = Invoke-CimMethod -InputObject $cim -MethodName 'UpdateScanMethod' -ErrorAction Stop
            Write-StoreOfficeLog 'Store scan requested.'
            return $true
        }
    } catch {
        Write-StoreOfficeLog "Store scan unavailable: $($_.Exception.Message)"
    }
    try {
        $task = Get-ScheduledTask -TaskName 'ScanForUpdates' -TaskPath '\Microsoft\Windows\InstallService\' -ErrorAction Stop
        if ($task) {
            Start-ScheduledTask -TaskName 'ScanForUpdates' -TaskPath '\Microsoft\Windows\InstallService\'
            Write-StoreOfficeLog 'Store install service scan started.'
            return $true
        }
    } catch {
        Write-StoreOfficeLog "Store scheduled scan unavailable: $($_.Exception.Message)"
    }
    return $false
}

try {
    $settings = $config.settings
    $storeOn = Get-UpdateDockSettingFlag -Settings $settings -Name 'updateStore' -Default $true
    $officeOn = Get-UpdateDockSettingFlag -Settings $settings -Name 'updateOffice' -Default $true
    if ($settings -and [string]$settings.includeStoreOffice -eq 'Off') {
        $storeOn = $false
        $officeOn = $false
    }
    if ($StoreOnly) { $officeOn = $false }
    if ($OfficeOnly) { $storeOn = $false }

    $queue = @()
    if (($StoreOnly -or $OfficeOnly) -and (Test-Path -LiteralPath $statePath)) {
        try {
            $previous = Read-UpdateDockJson -Path $statePath
            foreach ($item in @($previous.queue)) {
                if (-not $item) { continue }
                if ($StoreOnly -and [string]$item.source -eq 'office') { $queue += $item }
                if ($OfficeOnly -and [string]$item.source -eq 'store') { $queue += $item }
            }
        } catch {}
    }
    $winget = Find-UpdateDockWinget
    $batterySkip = 20
    if ($config.policy -and $null -ne $config.policy.batterySkipBelow) { $batterySkip = [int]$config.policy.batterySkipBelow }
    $preflight = Get-UpdateDockPreflight -BatterySkipBelow $batterySkip
    if ($Install -and -not $preflight.AllowHeavy) {
        Write-StoreOfficeLog "Skipping Store and Office installs ($($preflight.Reason))."
        $Install = $false
    }
    $timeoutMin = 15
    if ($config.policy -and $config.policy.installTimeoutMinutes) { $timeoutMin = [int]$config.policy.installTimeoutMinutes }
    $timeoutSec = [Math]::Max(60, $timeoutMin * 60)

    if ($storeOn) {
        $storeItems = @()
        if ($winget) {
            try {
                $storeItems = @(Get-UpdateDockAvailableUpgrades -WingetPath $winget -Source 'msstore')
            } catch {
                Write-StoreOfficeLog "Store catalog query failed: $($_.Exception.Message)"
            }
        }
        if ($storeItems.Count -eq 0) {
            $null = Invoke-StoreAgentScan
        }
        foreach ($pkg in $storeItems) {
            $id = [string]$pkg.Id
            if (-not $id) { continue }
            if (-not (Test-UpdateDockPackageAllowed -PackageId $id -Policy $config.policy)) { continue }
            $name = [string]$pkg.Name
            if (-not $name) { $name = 'Store app' }
            $queue += New-AppItem -Id $id -Name $name -Source 'store' -CurrentVersion ([string]$pkg.Version) -AvailableVersion ([string]$pkg.AvailableVersion)
        }
    } else {
        Write-StoreOfficeLog 'Store updates are off.'
    }

    $officeClient = $null
    $officeDeferred = $false
    if ($officeOn) {
        $officeClient = Get-UpdateDockOfficeClientPath
        if ($officeClient) {
            if (Test-UpdateDockOfficeRunning) {
                $officeDeferred = $true
                Write-StoreOfficeLog 'Office apps are open; leaving them running.'
            } elseif ($Install) {
                $queue += New-AppItem -Id 'Office.Microsoft365' -Name 'Microsoft 365' -Source 'office' -Status 'installing' -Progress 40
            }
        } else {
            Write-StoreOfficeLog 'Microsoft 365 is not installed.'
        }
    } else {
        Write-StoreOfficeLog 'Microsoft 365 updates are off.'
    }

    Write-UpdateDockAtomicJson -Path $statePath -Object (New-StoreOfficeState -Queue $queue)

    if (-not $Install -or $queue.Count -eq 0) {
        exit 0
    }

    for ($i = 0; $i -lt $queue.Count; $i++) {
        $item = $queue[$i]
        if ($StoreOnly -and [string]$item.source -ne 'store') { continue }
        if ($OfficeOnly -and [string]$item.source -ne 'office') { continue }
        $queue[$i].status = 'installing'
        $queue[$i].phase = 'installing'
        $queue[$i].progress = 40
        Write-UpdateDockAtomicJson -Path $statePath -Object (New-StoreOfficeState -Queue $queue)

        $ok = $true
        try {
            if ($item.source -eq 'store' -and $winget) {
                $result = Invoke-UpdateDockWingetUpgrade -WingetPath $winget -PackageId $item.packageId -Source 'msstore' -TimeoutSec $timeoutSec
                Write-StoreOfficeLog $result.Output
                $class = [string]$result.Class
                if ($result.TimedOut) { $class = 'failed' }
                if ($class -eq 'reboot') { Set-UpdateDockRestartTonight -Root $paths.Root }
                if ($class -notin @('success', 'reboot', 'skipped')) { $ok = $false }
            } elseif ($item.source -eq 'office' -and $officeClient -and -not $officeDeferred) {
                if (Test-UpdateDockOfficeRunning) {
                    Write-StoreOfficeLog 'Office opened during the run; leaving it alone.'
                    $ok = $true
                    $queue[$i].status = 'waiting_for_close'
                    $queue[$i].phase = 'waiting_for_close'
                    Write-UpdateDockAtomicJson -Path $statePath -Object (New-StoreOfficeState -Queue $queue)
                    continue
                }
                $officeArgs = Get-UpdateDockOfficeUpdateArgs
                $officeRun = Invoke-UpdateDockProcess -FilePath $officeClient -ArgumentList $officeArgs -TimeoutSec $timeoutSec
                Write-StoreOfficeLog $officeRun.Output
                $officeClass = Get-UpdateDockExitClass -ExitCode $officeRun.ExitCode
                if ($officeRun.TimedOut) { $officeClass = 'failed' }
                if ($officeClass -eq 'reboot') { Set-UpdateDockRestartTonight -Root $paths.Root }
                if ($officeClass -notin @('success', 'reboot', 'skipped')) { $ok = $false }
            }
        } catch {
            $ok = $false
            Write-StoreOfficeLog "Update failed: $($_.Exception.Message)"
        }

        if ($ok) {
            $queue[$i].status = 'completed'
            $queue[$i].phase = 'completed'
            $queue[$i].progress = 100
        } else {
            $queue[$i].status = 'failed'
            $queue[$i].phase = 'failed'
            $queue[$i].progress = 100
        }
        $failedNow = -not $ok
        $failLog = $null
        if ($failedNow) { $failLog = 'App update failed' }
        Write-UpdateDockAtomicJson -Path $statePath -Object (New-StoreOfficeState -Queue $queue -Failed $failedNow -FailureLog $failLog)
    }

    $live = @($queue | Where-Object { $_.status -notin @('completed', 'failed', 'waiting_for_close') })
    Write-UpdateDockAtomicJson -Path $statePath -Object (New-StoreOfficeState -Queue $live)
    exit 0
} catch {
    Write-StoreOfficeLog "Store and Office pass failed: $($_.Exception.Message)"
    Write-UpdateDockAtomicJson -Path $statePath -Object (New-StoreOfficeState -Failed $true -FailureLog $_.Exception.Message)
    exit 0
}
