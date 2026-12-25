#Requires -Version 5.1
<#
.SYNOPSIS
    Reads Windows Update Agent COM, reboot-pending keys, pause expiry, and Active Hours.
    Writes windows-state.json. Failures are logged and never surfaced as a user-facing error.
#>
[CmdletBinding()]
param(
    [string]$Root,
    [switch]$Install,
    [switch]$Resume
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'UpdateDock.Common.psm1'
Import-Module $modulePath -Force

$paths = Initialize-UpdateDockDirectories -Root $Root
$statePath = Join-Path $paths.Root 'windows-state.json'
$logPath = Join-Path $paths.Logs 'windows-update.log'
$config = Get-UpdateDockConfig -Root $paths.Root

function Write-WindowsLog {
    param([string]$Message)
    $stamp = [datetime]::UtcNow.ToString('s') + 'Z'
    $line = "[$stamp] $Message"
    Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8
}

function Test-RebootPending {
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
    )
    foreach ($key in $keys) {
        if (Test-Path -LiteralPath $key) { return $true }
    }
    return $false
}

function Get-PauseExpiry {
    $key = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
    if (-not (Test-Path -LiteralPath $key)) { return $null }
    $item = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
    if ($item -and $item.PauseUpdatesExpiryTime) { return [string]$item.PauseUpdatesExpiryTime }
    return $null
}

function Set-PauseOneDay {
    $key = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
    if (-not (Test-Path -LiteralPath $key)) {
        New-Item -Path $key -Force | Out-Null
    }
    $until = [datetime]::UtcNow.AddHours(24).ToString('yyyy-MM-ddTHH:mm:ssZ')
    New-ItemProperty -LiteralPath $key -Name 'PauseUpdatesExpiryTime' -Value $until -PropertyType String -Force | Out-Null
    return $until
}

function Clear-Pause {
    $key = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
    if (Test-Path -LiteralPath $key) {
        Remove-ItemProperty -LiteralPath $key -Name 'PauseUpdatesExpiryTime' -ErrorAction SilentlyContinue
    }
}

function Get-ActiveHours {
    $key = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
    $start = 8
    $end = 18
    if (Test-Path -LiteralPath $key) {
        $item = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if ($item -and $null -ne $item.ActiveHoursStart) { $start = [int]$item.ActiveHoursStart }
        if ($item -and $null -ne $item.ActiveHoursEnd) { $end = [int]$item.ActiveHoursEnd }
    }
    return @{ Start = $start; End = $end }
}

function New-WindowsState {
    param(
        [string]$Status = 'up_to_date',
        [string]$Title = 'Windows',
        [int]$Progress = 0,
        [string]$Phase = 'idle',
        [bool]$RestartPending = $false,
        [string]$DeferredUntil,
        [bool]$Failed = $false,
        [string]$FailureLog
    )
    [pscustomobject]@{
        status         = $Status
        title          = $Title
        progress       = $Progress
        phase          = $Phase
        restartPending = $RestartPending
        deferredUntil  = $DeferredUntil
        lastCheckAt    = [datetime]::UtcNow.ToString('o')
        failed         = $Failed
        failureLog     = $FailureLog
    }
}

try {
    $settings = $null
    if ($config.settings) { $settings = $config.settings }

    if ($Resume) { Clear-Pause }

    $defer = $false
    if ($settings -and [string]$settings.deferUpdates -eq '1day') { $defer = $true }
    if ($defer -and -not $Resume) {
        $until = Set-PauseOneDay
        $state = New-WindowsState -Status 'deferred' -Phase 'deferred' -DeferredUntil $until
        Write-UpdateDockAtomicJson -Path $statePath -Object $state
        Write-WindowsLog "Deferred Windows updates until $until."
        exit 0
    }

    $expiry = Get-PauseExpiry
    if ($expiry) {
        try {
            if ([datetime]$expiry -gt [datetime]::UtcNow) {
                $state = New-WindowsState -Status 'deferred' -Phase 'deferred' -DeferredUntil ([datetime]$expiry).ToUniversalTime().ToString('o')
                Write-UpdateDockAtomicJson -Path $statePath -Object $state
                exit 0
            }
        } catch {}
    }

    if (Test-RebootPending) {
        $restartMode = 'Tonight'
        if ($settings -and $settings.restartMode) { $restartMode = [string]$settings.restartMode }
        $hours = Get-ActiveHours
        Write-WindowsLog "Restart pending. Mode=$restartMode ActiveHours=$($hours.Start)-$($hours.End)"
        $state = New-WindowsState -Status 'restart_tonight' -Phase 'restart' -Progress 100 -RestartPending $true
        Write-UpdateDockAtomicJson -Path $statePath -Object $state
        if ($restartMode -eq 'Automatic') {
            Write-WindowsLog 'Automatic restart requested; Windows will restart outside active hours.'
        }
        exit 0
    }

    $session = New-Object -ComObject Microsoft.Update.Session
    $searcher = $session.CreateUpdateSearcher()
    $result = $searcher.Search('IsInstalled=0 and IsHidden=0')
    $count = [int]$result.Updates.Count
    Write-WindowsLog "Search found $count update(s)."

    if ($count -eq 0) {
        $state = New-WindowsState
        Write-UpdateDockAtomicJson -Path $statePath -Object $state
        exit 0
    }

    $title = 'Windows security'
    try {
        $first = $result.Updates.Item(0)
        if ($first.Categories) {
            foreach ($cat in $first.Categories) {
                if ([string]$cat.Name -match 'Security') { $title = 'Windows security'; break }
                $title = 'Windows'
            }
        }
    } catch {}

    $busy = New-WindowsState -Status 'updating' -Title $title -Progress 12 -Phase 'downloading'
    Write-UpdateDockAtomicJson -Path $statePath -Object $busy

    if (-not $Install) {
        exit 0
    }

    $toInstall = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($update in $result.Updates) {
        if (-not $update.EulaAccepted) { $update.AcceptEula() }
        [void]$toInstall.Add($update)
    }

    $downloader = $session.CreateUpdateDownloader()
    $downloader.Updates = $toInstall
    $null = $downloader.Download()
    $mid = New-WindowsState -Status 'updating' -Title $title -Progress 70 -Phase 'installing'
    Write-UpdateDockAtomicJson -Path $statePath -Object $mid

    $installer = $session.CreateUpdateInstaller()
    $installer.Updates = $toInstall
    $installResult = $installer.Install()
    Write-WindowsLog "Install result=$($installResult.ResultCode) reboot=$($installResult.RebootRequired)"

    if (Test-RebootPending -or $installResult.RebootRequired) {
        $state = New-WindowsState -Status 'restart_tonight' -Phase 'restart' -Progress 100 -RestartPending $true
    } else {
        $state = New-WindowsState
    }
    Write-UpdateDockAtomicJson -Path $statePath -Object $state
    exit 0
} catch {
    Write-WindowsLog "Windows Update check failed: $($_.Exception.Message)"
    $quiet = New-WindowsState -Failed $true -FailureLog $_.Exception.Message
    Write-UpdateDockAtomicJson -Path $statePath -Object $quiet
    exit 0
}
