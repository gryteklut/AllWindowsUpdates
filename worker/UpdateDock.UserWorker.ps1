#Requires -Version 5.1
<#
.SYNOPSIS
    Unprivileged user-scope upgrade worker. Runs in the logged-on user session
    and never requests elevation.
.PARAMETER DryRun
    Discover and write user-scope state without installing.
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

function Write-UserWorkerLog {
    param([string]$Message)
    $stamp = [datetime]::UtcNow.ToString('s') + 'Z'
    Write-Output "[$stamp] $Message"
}

$gate = Enter-UpdateDockWorkerMutex -TimeoutMs 15000
if (-not $gate.Owned) {
    Write-UserWorkerLog 'Another worker run is already active.'
    return
}

try {
    $paths = Initialize-UpdateDockDirectories -Root $Root
    Invoke-UpdateDockLogHygiene -LogsDir $paths.Logs
    $config = Get-UpdateDockConfig -Root $paths.Root
    $statePath = Join-Path $paths.Root 'user-scope-state.json'
    $requestPath = Join-Path $paths.Root 'user-scope-request.json'

    $force = $false
    $requested = @()
    if (Test-Path -LiteralPath $requestPath) {
        try {
            $req = Read-UpdateDockJson -Path $requestPath
            if ($req -and $req.force) { $force = [bool]$req.force }
            if ($req -and $req.packages) { $requested = @($req.packages) }
        } catch {}
    }

    $batterySkip = 20
    if ($null -ne $config.policy.batterySkipBelow) { $batterySkip = [int]$config.policy.batterySkipBelow }
    $preflight = Get-UpdateDockPreflight -Force:$force -BatterySkipBelow $batterySkip
    $timeoutMin = 15
    if ($config.policy.installTimeoutMinutes) { $timeoutMin = [int]$config.policy.installTimeoutMinutes }
    $timeoutSec = [Math]::Max(1, $timeoutMin * 60)
    $modsDirs = @(
        (Join-Path $paths.Root 'mods'),
        (Join-Path $PSScriptRoot 'mods')
    )

    $winget = Find-UpdateDockWinget
    if (-not $winget) {
        Write-UpdateDockAtomicJson -Path $statePath -Object ([pscustomobject]@{
            generatedAt = [datetime]::UtcNow.ToString('o')
            queue       = @()
        })
        return
    }

    $upgrades = @()
    try {
        $upgrades = @(Get-UpdateDockAvailableUpgrades -WingetPath $winget -Scope 'user')
    } catch {
        Write-UserWorkerLog "User-scope query failed: $($_.Exception.Message)"
    }

    $byId = @{}
    foreach ($pkg in $upgrades) {
        if (-not $pkg -or -not $pkg.Id) { continue }
        $byId[[string]$pkg.Id] = $pkg
    }
    foreach ($item in $requested) {
        if (-not $item -or -not $item.packageId) { continue }
        $id = [string]$item.packageId
        if (-not $byId.ContainsKey($id)) {
            $byId[$id] = [pscustomobject]@{
                Id               = $id
                Name             = [string]$item.name
                Version          = [string]$item.currentVersion
                AvailableVersion = [string]$item.availableVersion
            }
        }
    }

    $queue = @()
    foreach ($id in @($byId.Keys)) {
        $pkg = $byId[$id]
        if (-not (Test-UpdateDockPackageAllowed -PackageId $id -Policy $config.policy)) { continue }
        if (Test-UpdateDockCircuitOpen -Root $paths.Root -PackageId $id) { continue }
        $running = $false
        try { $running = Test-UpdateDockAppRunning -PackageId $id -PackageName $pkg.Name } catch { $running = $false }
        if ($running) {
            Write-UserWorkerLog "$id is open; leaving it running."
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
            scope             = 'user'
        }
    }

    Write-UpdateDockAtomicJson -Path $statePath -Object ([pscustomobject]@{
        generatedAt = [datetime]::UtcNow.ToString('o')
        queue       = @($queue)
    })

    if ($DryRun -or -not $config.policy.autoUpdate -or -not $preflight.AllowHeavy) {
        Write-UserWorkerLog "User-scope dry run or preflight hold. Queue=$($queue.Count)"
        return
    }

    $needsRestart = $false
    for ($i = 0; $i -lt $queue.Count; $i++) {
        $item = $queue[$i]
        if (Test-UpdateDockAppRunning -PackageId $item.packageId -PackageName $item.name) {
            $queue[$i].status = 'waiting_for_close'
            $queue[$i].phase = 'waiting_for_close'
            continue
        }
        $pre = Invoke-UpdateDockModHook -PackageId $item.packageId -Phase 'preinstall' -ModsDirs $modsDirs -TimeoutSec 60
        if ($pre.Ran -and -not $pre.Ok) {
            $queue[$i].status = 'failed'
            $queue[$i].phase = 'failed'
            continue
        }
        $queue[$i].status = 'installing'
        $queue[$i].phase = 'installing'
        $queue[$i].progress = 70
        Write-UpdateDockAtomicJson -Path $statePath -Object ([pscustomobject]@{
            generatedAt = [datetime]::UtcNow.ToString('o')
            queue       = @($queue)
        })

        $result = Invoke-UpdateDockWingetUpgrade -WingetPath $winget -PackageId $item.packageId -Scope 'user' -TimeoutSec $timeoutSec
        $class = [string]$result.Class
        if ($result.TimedOut) { $class = 'failed' }
        $null = Write-UpdateDockLog -LogsDir $paths.Logs -PackageId $item.packageId -Content $result.Output
        Register-UpdateDockPackageResult -Root $paths.Root -PackageId $item.packageId -Class $class -ExitCode $result.ExitCode

        if ($class -in @('success', 'reboot')) {
            $queue[$i].status = 'completed'
            $queue[$i].phase = 'completed'
            $queue[$i].progress = 100
            if ($class -eq 'reboot') { $needsRestart = $true }
            $null = Invoke-UpdateDockModHook -PackageId $item.packageId -Phase 'installed' -ModsDirs $modsDirs -TimeoutSec 60
        } elseif ($class -eq 'skipped') {
            $queue[$i].status = 'completed'
            $queue[$i].phase = 'skipped'
        } else {
            $queue[$i].status = 'failed'
            $queue[$i].phase = 'failed'
        }
    }

    if ($needsRestart) { Set-UpdateDockRestartTonight -Root $paths.Root }
    $live = @($queue | Where-Object { $_.status -notin @('completed', 'failed') })
    Write-UpdateDockAtomicJson -Path $statePath -Object ([pscustomobject]@{
        generatedAt = [datetime]::UtcNow.ToString('o')
        queue       = @($live)
    })
    Write-UserWorkerLog "User-scope finished. Queue=$($live.Count)"
} finally {
    Exit-UpdateDockWorkerMutex -Gate $gate
}
