#Requires -Version 5.1
<#
.SYNOPSIS
    Detects Dell / Lenovo / HP driver and firmware updates and writes device-state.json.
    Other vendors and virtual machines no-op. Failures stay on disk.
#>
[CmdletBinding()]
param(
    [string]$Root,
    [string]$Manufacturer,
    [switch]$Install
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'UpdateDock.Common.psm1'
Import-Module $modulePath -Force

$paths = Initialize-UpdateDockDirectories -Root $Root
$statePath = Join-Path $paths.Root 'device-state.json'
$logPath = Join-Path $paths.Logs 'device-update.log'
$config = Get-UpdateDockConfig -Root $paths.Root

function Write-DeviceLog {
    param([string]$Message)
    $stamp = [datetime]::UtcNow.ToString('s') + 'Z'
    Add-Content -LiteralPath $logPath -Value "[$stamp] $Message" -Encoding UTF8
}

function New-DeviceState {
    param(
        [string]$Vendor = 'none',
        [string]$Status = 'idle',
        [array]$Queue = @(),
        [bool]$Failed = $false,
        [string]$FailureLog
    )
    [pscustomobject]@{
        vendor     = $Vendor
        status     = $Status
        queue      = @($Queue)
        lastCheckAt = [datetime]::UtcNow.ToString('o')
        failed     = $Failed
        failureLog = $FailureLog
    }
}

function New-DeviceItem {
    param(
        [string]$Id,
        [string]$Name,
        [string]$Status = 'queued',
        [int]$Progress = 0
    )
    [pscustomobject]@{
        packageId         = $Id
        name              = $Name
        currentVersion    = ''
        availableVersion  = ''
        status            = $Status
        progress          = $Progress
        phase             = $Status
        bytesPerSecond    = $null
        logFile           = 'device-update.log'
    }
}

try {
    $settings = $config.settings
    $enabled = Get-UpdateDockSettingFlag -Settings $settings -Name 'updateDrivers' -Default $true
    if ($settings -and [string]$settings.driversFirmware -eq 'Off') { $enabled = $false }
    if (-not $enabled) {
        Write-DeviceLog 'Driver and firmware updates are off.'
        Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState)
        exit 0
    }

    $vendor = Get-UpdateDockDeviceVendor -Manufacturer $Manufacturer
    Write-DeviceLog "Vendor=$vendor"
    if ($vendor -eq 'none') {
        Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState)
        exit 0
    }

    $queue = @()
    if ($vendor -eq 'dell') {
        $cli = Find-UpdateDockDellCommandUpdate
        if (-not $cli) {
            Write-DeviceLog 'Dell update tool is not installed.'
            Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState -Vendor $vendor)
            exit 0
        }
        $report = Join-Path $paths.Logs 'dell-scan.xml'
        $scan = & $cli /scan "-report=$report" 2>&1 | Out-String
        Write-DeviceLog $scan
        if (Test-Path -LiteralPath $report) {
            try {
                [xml]$xml = Get-Content -LiteralPath $report -Raw
                $nodes = @($xml.SelectNodes('//update') + $xml.SelectNodes('//Update'))
                foreach ($node in $nodes) {
                    if (-not $node) { continue }
                    $raw = [string]$node.name
                    if (-not $raw) { $raw = [string]$node.Name }
                    if (-not $raw) { $raw = [string]$node.InnerText }
                    $friendly = ConvertTo-UpdateDockDeviceName -RawName $raw
                    $id = 'device.' + (($friendly -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLowerInvariant())
                    $queue += New-DeviceItem -Id $id -Name $friendly
                }
            } catch {
                Write-DeviceLog "Dell scan parse failed: $($_.Exception.Message)"
            }
        }
        if ($queue.Count -eq 0 -and $scan -match '(?i)updates? available|applicable') {
            $queue += New-DeviceItem -Id 'device.update' -Name 'Device update'
        }
    }
    elseif ($vendor -eq 'lenovo') {
        if (-not (Test-UpdateDockLenovoUpdateModule)) {
            Write-DeviceLog 'Lenovo update module is not installed.'
            Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState -Vendor $vendor)
            exit 0
        }
        Import-Module LSUClient -ErrorAction Stop
        $found = @(Get-LSUpdate -ErrorAction Stop)
        foreach ($item in $found) {
            $raw = [string]$item.Title
            if (-not $raw) { $raw = [string]$item.Name }
            $friendly = ConvertTo-UpdateDockDeviceName -RawName $raw
            $id = 'device.' + (($friendly -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLowerInvariant())
            $queue += New-DeviceItem -Id $id -Name $friendly
        }
    }
    elseif ($vendor -eq 'hp') {
        $hpia = Find-UpdateDockHpImageAssistant
        if (-not $hpia) {
            Write-DeviceLog 'HP update tool is not installed.'
            Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState -Vendor $vendor)
            exit 0
        }
        $reportDir = Join-Path $paths.Logs 'hpia'
        if (-not (Test-Path -LiteralPath $reportDir)) {
            New-Item -ItemType Directory -Path $reportDir -Force | Out-Null
        }
        $scan = & $hpia /Operation:Analyze /Category:All /Selection:All /Action:List /Silent "/ReportFolder:$reportDir" 2>&1 | Out-String
        Write-DeviceLog $scan
        $reports = @(Get-ChildItem -LiteralPath $reportDir -Filter '*.xml' -ErrorAction SilentlyContinue)
        foreach ($file in $reports) {
            try {
                [xml]$xml = Get-Content -LiteralPath $file.FullName -Raw
                $nodes = @($xml.SelectNodes('//Recommendation') + $xml.SelectNodes('//Update'))
                foreach ($node in $nodes) {
                    if (-not $node) { continue }
                    $raw = [string]$node.Name
                    if (-not $raw) { $raw = [string]$node.InnerText }
                    $friendly = ConvertTo-UpdateDockDeviceName -RawName $raw
                    $id = 'device.' + (($friendly -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLowerInvariant())
                    $queue += New-DeviceItem -Id $id -Name $friendly
                }
            } catch {
                Write-DeviceLog "HP scan parse failed: $($_.Exception.Message)"
            }
        }
    }

    # Collapse duplicate friendly names so the flyout stays short.
    $seen = @{}
    $unique = @()
    foreach ($item in $queue) {
        if ($seen.ContainsKey($item.name)) { continue }
        $seen[$item.name] = $true
        $unique += $item
    }
    $queue = $unique

    if ($queue.Count -eq 0) {
        Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState -Vendor $vendor)
        exit 0
    }

    if (-not $Install) {
        Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState -Vendor $vendor -Status 'idle' -Queue @())
        exit 0
    }

    for ($i = 0; $i -lt $queue.Count; $i++) {
        $queue[$i].status = 'downloading'
        $queue[$i].phase = 'downloading'
        $queue[$i].progress = 40
        Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState -Vendor $vendor -Status 'updating' -Queue $queue)
    }

    $ok = $true
    try {
        if ($vendor -eq 'dell') {
            $cli = Find-UpdateDockDellCommandUpdate
            $apply = & $cli /applyUpdates -silent -reboot=disable 2>&1 | Out-String
            Write-DeviceLog $apply
            if ($LASTEXITCODE -ne 0) { $ok = $false }
        } elseif ($vendor -eq 'lenovo') {
            Import-Module LSUClient -ErrorAction Stop
            $found = @(Get-LSUpdate -ErrorAction Stop)
            if ($found.Count -gt 0) {
                $null = $found | Install-LSUpdate -ErrorAction Stop
            }
        } elseif ($vendor -eq 'hp') {
            $hpia = Find-UpdateDockHpImageAssistant
            $apply = & $hpia /Operation:Analyze /Category:All /Selection:All /Action:Install /Silent /noninteractive 2>&1 | Out-String
            Write-DeviceLog $apply
            if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 3010) { $ok = $false }
        }
    } catch {
        $ok = $false
        Write-DeviceLog "Device install failed: $($_.Exception.Message)"
    }

    if ($ok) {
        Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState -Vendor $vendor)
    } else {
        Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState -Vendor $vendor -Failed $true -FailureLog 'Device update failed')
    }
    exit 0
} catch {
    Write-DeviceLog "Device update check failed: $($_.Exception.Message)"
    Write-UpdateDockAtomicJson -Path $statePath -Object (New-DeviceState -Failed $true -FailureLog $_.Exception.Message)
    exit 0
}
